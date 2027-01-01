use std::ffi::{c_char, c_int, c_void};

use fs_ntfs::attr_io::{self, AttrType};
use fs_ntfs::attr_resize;
use fs_ntfs::block_io::BlockIo;
use fs_ntfs::data_runs;
use fs_ntfs::error::Error as NtfsError;
use fs_ntfs::mft_io;
use fs_ntfs::read::{self, Stat};
use fs_ntfs::record_build;
use fs_ntfs::upcase::UpcaseTable;
use fs_ntfs::write;

use crate::{
    copy_str_to_c, cstr_to_str, ffi_guard, set_error, set_ntfs_error,
    DirentAttrCb, DirentCb, ThlntfsAttr, ThlntfsDirent, ThlntfsVolume,
    THLNTFS_FT_DIR, THLNTFS_FT_FILE, THLNTFS_FT_SYMLINK, THLNTFS_NAME_MAX_BYTES,
    THLNTFS_ROOT_RECORD,
};

const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x0400;
const FILE_ATTRIBUTE_READONLY: u32 = 0x0001;
const NT_UNIX_EPOCH_DIFF_SECS: i64 = 11_644_473_600;

fn nt_parts(nt: u64) -> (i64, u32) {
    (
        read::nt_to_unix(nt),
        ((nt % 10_000_000) * 100) as u32,
    )
}

pub(crate) fn unix_sec_to_nt(sec: i64) -> u64 {
    sec.saturating_add(NT_UNIX_EPOCH_DIFF_SECS)
        .max(0)
        .saturating_mul(10_000_000) as u64
}

pub(crate) fn stat_to_attr_with_io<T: BlockIo + ?Sized>(
    io: &mut T,
    record_number: u64,
    cluster_size: u32,
    s: &Stat,
) -> ThlntfsAttr {
    let mut attr = stat_to_attr(record_number, cluster_size, s);
    if attr.file_type == THLNTFS_FT_SYMLINK && attr.size == 0 {
        if let Some(target_len) = crate::mutations::readlink_byte_len_by_record(io, record_number) {
            attr.size = target_len as u64;
        }
    }
    attr
}

pub(crate) fn stat_to_attr(record_number: u64, cluster_size: u32, s: &Stat) -> ThlntfsAttr {
    let (atime_sec, atime_nsec) = nt_parts(s.accessed_nt);
    let (mtime_sec, mtime_nsec) = nt_parts(s.modified_nt);
    let (ctime_sec, ctime_nsec) = nt_parts(s.mft_modified_nt);
    let (crtime_sec, crtime_nsec) = nt_parts(s.created_nt);

    let file_type = if s.file_attributes & FILE_ATTRIBUTE_REPARSE_POINT != 0 && !s.is_dir {
        THLNTFS_FT_SYMLINK
    } else if s.is_dir {
        THLNTFS_FT_DIR
    } else {
        THLNTFS_FT_FILE
    };

    let readonly = s.file_attributes & FILE_ATTRIBUTE_READONLY != 0;
    // Windows 目录常带 FILE_ATTRIBUTE_READONLY 以标识自定义视图，不应阻断目录写入
    let mode: u16 = if s.is_dir {
        0o755
    } else if file_type == THLNTFS_FT_SYMLINK {
        0o777
    } else if readonly {
        0o444
    } else {
        0o644
    };

    let csize = u64::from(cluster_size.max(512));
    let alloc_size = if s.size == 0 {
        0
    } else {
        s.size.div_ceil(csize).saturating_mul(csize)
    };

    ThlntfsAttr {
        record_number,
        size: s.size,
        alloc_size,
        atime_sec,
        mtime_sec,
        ctime_sec,
        crtime_sec,
        atime_nsec,
        mtime_nsec,
        ctime_nsec,
        crtime_nsec,
        file_attributes: s.file_attributes,
        mode,
        link_count: s.link_count.max(1),
        file_type,
        _pad: [0; 7],
    }
}

fn names_equal_ntfs(upcase: &UpcaseTable, a: &str, b: &str) -> bool {
    let au: Vec<u16> = a.encode_utf16().collect();
    let bu: Vec<u16> = b.encode_utf16().collect();
    upcase.cmp_names(&au, &bu) == std::cmp::Ordering::Equal
}

fn fill_dirent_type(record_number: u64, file_type: u8, name: &str) -> ThlntfsDirent {
    let mut entry = ThlntfsDirent {
        record_number,
        file_type,
        _pad: 0,
        name_len: 0,
        name: [0; THLNTFS_NAME_MAX_BYTES],
    };
    entry.name_len = copy_str_to_c(name, &mut entry.name);
    entry
}

fn fill_dirent(record_number: u64, is_dir: bool, name: &str) -> ThlntfsDirent {
    fill_dirent_type(
        record_number,
        if is_dir { THLNTFS_FT_DIR } else { THLNTFS_FT_FILE },
        name,
    )
}

#[no_mangle]
pub extern "C" fn thlntfs_lookup_in_dir(
    vol: *mut ThlntfsVolume,
    dir_record: u64,
    name: *const c_char,
    out_entry: *mut ThlntfsDirent,
    out_attr: *mut ThlntfsAttr,
) -> c_int {
    ffi_guard(-1, || {
        if vol.is_null() {
            set_error(libc::EINVAL, "null volume handle");
            return -1;
        }
        let Ok(target_name) = (unsafe { cstr_to_str(name, "name") }) else {
            return -1;
        };
        let vol_ref = unsafe { &*vol };
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };

        let entries = match read::read_dir_entries(&mut *io, dir_record) {
            Ok(list) => list,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };

        // 优先精确匹配；仅当精确匹配未命中时再走 NTFS 大小写不敏感匹配，优先复用挂载期缓存的 $UpCase 表
        let exact_match = entries
            .iter()
            .filter(|e| read::listed_to_hosts(e))
            .find(|e| e.name == target_name);

        let found = if let Some(hit) = exact_match {
            Some(hit)
        } else {
            let loaded_upcase;
            let upcase: &UpcaseTable = if let Some(ref cached) = vol_ref.upcase {
                cached
            } else {
                loaded_upcase = match UpcaseTable::load_io(&mut *io) {
                    Ok(u) => u,
                    Err(e) => {
                        set_ntfs_error(&e);
                        return -1;
                    }
                };
                &loaded_upcase
            };
            entries
                .iter()
                .filter(|e| read::listed_to_hosts(e))
                .find(|e| names_equal_ntfs(upcase, &e.name, target_name))
        };

        let Some(matched) = found else {
            set_error(libc::ENOENT, format!("entry '{target_name}' not found"));
            return -1;
        };

        let stat = match read::read_stat(&mut *io, matched.record_number) {
            Ok(s) => s,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };

        let built_attr = stat_to_attr_with_io(&mut *io, matched.record_number, vol_ref.cluster_size, &stat);
        if !out_entry.is_null() {
            unsafe {
                *out_entry = fill_dirent_type(matched.record_number, built_attr.file_type, &matched.name);
            }
        }
        if !out_attr.is_null() {
            unsafe {
                *out_attr = built_attr;
            }
        }
        0
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_stat_record(
    vol: *mut ThlntfsVolume,
    record_number: u64,
    out_attr: *mut ThlntfsAttr,
) -> c_int {
    ffi_guard(-1, || {
        if vol.is_null() || out_attr.is_null() {
            set_error(libc::EINVAL, "null vol or out_attr");
            return -1;
        }
        let vol_ref = unsafe { &*vol };
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };
        let stat = match read::read_stat(&mut *io, record_number) {
            Ok(s) => s,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        let built = stat_to_attr_with_io(&mut *io, record_number, vol_ref.cluster_size, &stat);
        unsafe {
            *out_attr = built;
        }
        0
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_readdir(
    vol: *mut ThlntfsVolume,
    dir_record: u64,
    start_cookie: u64,
    cb: DirentCb,
    cb_ctx: *mut c_void,
) -> c_int {
    ffi_guard(-1, || {
        if vol.is_null() {
            set_error(libc::EINVAL, "null volume handle");
            return -1;
        }
        let Some(callback) = cb else {
            set_error(libc::EINVAL, "null dirent callback");
            return -1;
        };
        let vol_ref = unsafe { &*vol };
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };

        let mut entries: Vec<_> = match read::read_dir_entries(&mut *io, dir_record) {
            Ok(list) => list.into_iter().filter(read::listed_to_hosts).collect(),
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        // 必须先释放卷互斥锁再触发 C/Swift 回调，防止回调重入死锁
        drop(io);
        // 按 UTF-8 稳定排序确保增量 cookie 分页不重不漏
        entries.sort_by(|a, b| a.name.cmp(&b.name));

        let start = start_cookie as usize;
        if start >= entries.len() {
            return 0;
        }
        for (idx, item) in entries.iter().enumerate().skip(start) {
            let dirent = fill_dirent(item.record_number, item.is_dir, &item.name);
            let next_cookie = (idx + 1) as u64;
            let keep_going = unsafe { callback(cb_ctx, &dirent, next_cookie) };
            if keep_going == 0 {
                break;
            }
        }
        0
    })
}

/// 批量目录枚举（按需一次性在单次卷锁内取齐每批 128 项的元数据，消除 N+1 跨 FFI 锁开销）
#[no_mangle]
pub extern "C" fn thlntfs_readdir_with_attrs(
    vol: *mut ThlntfsVolume,
    dir_record: u64,
    start_cookie: u64,
    include_attrs: bool,
    cb: DirentAttrCb,
    cb_ctx: *mut c_void,
) -> c_int {
    ffi_guard(-1, || {
        if vol.is_null() {
            set_error(libc::EINVAL, "null volume handle");
            return -1;
        }
        let Some(callback) = cb else {
            set_error(libc::EINVAL, "null dirent attr callback");
            return -1;
        };
        let vol_ref = unsafe { &*vol };
        let mut entries: Vec<_> = {
            let Ok(mut io) = vol_ref.io.lock() else {
                set_error(libc::EIO, "volume mutex poisoned");
                return -1;
            };
            match read::read_dir_entries(&mut *io, dir_record) {
                Ok(list) => list.into_iter().filter(read::listed_to_hosts).collect(),
                Err(e) => {
                    set_ntfs_error(&e);
                    return -1;
                }
            }
        };

        entries.sort_by(|a, b| a.name.cmp(&b.name));
        let start = start_cookie as usize;
        if start >= entries.len() {
            return 0;
        }

        const BATCH_SIZE: usize = 128;
        let remaining = &entries[start..];
        let mut batch_offset = 0usize;

        while batch_offset < remaining.len() {
            let batch_end = (batch_offset + BATCH_SIZE).min(remaining.len());
            let slice = &remaining[batch_offset..batch_end];

            let mut prepared: Vec<(ThlntfsDirent, Option<ThlntfsAttr>, u64)> =
                Vec::with_capacity(slice.len());

            if include_attrs {
                let Ok(mut io) = vol_ref.io.lock() else {
                    set_error(libc::EIO, "volume mutex poisoned");
                    return -1;
                };
                for (i, item) in slice.iter().enumerate() {
                    let next_cookie = (start + batch_offset + i + 1) as u64;
                    if let Ok(stat) = read::read_stat(&mut *io, item.record_number) {
                        let attr =
                            stat_to_attr_with_io(&mut *io, item.record_number, vol_ref.cluster_size, &stat);
                        let dirent =
                            fill_dirent_type(item.record_number, attr.file_type, &item.name);
                        prepared.push((dirent, Some(attr), next_cookie));
                    } else {
                        let dirent = fill_dirent(item.record_number, item.is_dir, &item.name);
                        prepared.push((dirent, None, next_cookie));
                    }
                }
            } else {
                for (i, item) in slice.iter().enumerate() {
                    let next_cookie = (start + batch_offset + i + 1) as u64;
                    let dirent = fill_dirent(item.record_number, item.is_dir, &item.name);
                    prepared.push((dirent, None, next_cookie));
                }
            }

            // 锁外派发 C/Swift 回调，防止重入死锁且当 packer 满时提前停止后续批处理
            for (dirent, attr_opt, next_cookie) in &prepared {
                let attr_ptr = attr_opt
                    .as_ref()
                    .map(|a| a as *const ThlntfsAttr)
                    .unwrap_or(std::ptr::null());
                let keep_going = unsafe { callback(cb_ctx, dirent, attr_ptr, *next_cookie) };
                if keep_going == 0 {
                    return 0;
                }
            }

            batch_offset = batch_end;
        }
        0
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_read_record(
    vol: *mut ThlntfsVolume,
    record_number: u64,
    offset: u64,
    buf: *mut u8,
    len: u64,
) -> i64 {
    ffi_guard(-1, || {
        if vol.is_null() {
            set_error(libc::EINVAL, "null volume handle");
            return -1;
        }
        if len == 0 {
            return 0;
        }
        if buf.is_null() {
            set_error(libc::EINVAL, "null read buffer");
            return -1;
        }
        let vol_ref = unsafe { &*vol };
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };
        let want = usize::try_from(len).unwrap_or(usize::MAX);
        match read::read_attribute_range(&mut *io, record_number, AttrType::Data, None, offset, want) {
            Ok(data) => {
                let n = data.len().min(want);
                unsafe {
                    std::ptr::copy_nonoverlapping(data.as_ptr(), buf, n);
                }
                n as i64
            }
            Err(e) => {
                set_ntfs_error(&e);
                -1
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_pwrite_path(
    vol: *mut ThlntfsVolume,
    path: *const c_char,
    offset: u64,
    buf: *const u8,
    len: u64,
) -> i64 {
    ffi_guard(-1, || {
        if vol.is_null() {
            set_error(libc::EINVAL, "null volume handle");
            return -1;
        }
        let Ok(path_str) = (unsafe { cstr_to_str(path, "path") }) else {
            return -1;
        };
        let vol_ref = unsafe { &*vol };
        if vol_ref.readonly {
            set_error(libc::EROFS, "volume mounted read-only");
            return -1;
        }
        if len == 0 {
            return 0;
        }
        if buf.is_null() {
            set_error(libc::EINVAL, "null write buffer");
            return -1;
        }
        let data = unsafe { std::slice::from_raw_parts(buf, len as usize) };
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };
        match with_mapping_capacity_retry(&mut *io, path_str, |dev| {
            write::write_at_io(dev, path_str, offset, data)
        }) {
            Ok(written) => written as i64,
            Err(e) => {
                set_ntfs_error(&e);
                -1
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_pwrite_record(
    vol: *mut ThlntfsVolume,
    record_number: u64,
    fallback_path: *const c_char,
    offset: u64,
    buf: *const u8,
    len: u64,
) -> i64 {
    ffi_guard(-1, || {
        if vol.is_null() {
            set_error(libc::EINVAL, "null volume handle");
            return -1;
        }
        let hint = if fallback_path.is_null() {
            None
        } else {
            let Ok(s) = (unsafe { cstr_to_str(fallback_path, "fallback_path") }) else {
                return -1;
            };
            Some(s)
        };
        let vol_ref = unsafe { &*vol };
        if vol_ref.readonly {
            set_error(libc::EROFS, "volume mounted read-only");
            return -1;
        }
        if len == 0 {
            return 0;
        }
        if buf.is_null() {
            set_error(libc::EINVAL, "null write buffer");
            return -1;
        }
        let data = unsafe { std::slice::from_raw_parts(buf, len as usize) };
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };
        let valid_path = match resolve_record_to_valid_path_io(&mut *io, record_number, hint) {
            Ok(p) => p,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        match with_mapping_capacity_retry_record(&mut *io, record_number, |dev| {
            write::write_at_io(dev, &valid_path, offset, data)
        }) {
            Ok(written) => written as i64,
            Err(e) => {
                set_ntfs_error(&e);
                -1
            }
        }
    })
}

/// 根据 MFT 记录号解析一条当前仍有效的目录树路径。
/// 优先校验 `hint_path` 是否精确指向 `record_number`，解决多硬链接删名或路径漂移导致的失配问题。
pub(crate) fn resolve_record_to_valid_path_io<T: BlockIo + ?Sized>(
    io: &mut T,
    record_number: u64,
    hint_path: Option<&str>,
) -> Result<String, NtfsError> {
    if record_number == THLNTFS_ROOT_RECORD {
        return Ok("/".to_string());
    }
    if let Some(hint) = hint_path.filter(|s| !s.is_empty()) {
        if let Ok(resolved) = write::resolve_path_to_record_number_io(io, hint) {
            if resolved == record_number {
                return Ok(hint.to_string());
            }
        }
    }
    reconstruct_path_for_record(io, record_number, 0)
}

fn reconstruct_path_for_record<T: BlockIo + ?Sized>(
    io: &mut T,
    record_number: u64,
    depth: usize,
) -> Result<String, NtfsError> {
    if record_number == THLNTFS_ROOT_RECORD {
        return Ok("/".to_string());
    }
    if depth > 64 {
        return Err(NtfsError::io("path reconstruction depth exceeded 64"));
    }
    let (_, record) = mft_io::read_mft_record_io(io, record_number)?;
    let mut candidates: Vec<(u8, u64, String)> = Vec::new();
    for loc in attr_io::iter_attributes(&record) {
        if loc.type_code != AttrType::FileName as u32 || !loc.is_resident {
            continue;
        }
        let Some(val_off) = loc.resident_value_offset else {
            continue;
        };
        let v = loc.attr_offset + val_off as usize;
        let len = loc.resident_value_length.unwrap_or(0) as usize;
        if len < 0x42 || v + len > record.len() {
            continue;
        }
        let parent_ref = u64::from_le_bytes(
            record[v..v + 8]
                .try_into()
                .map_err(|_| NtfsError::io("invalid parent ref slice"))?,
        );
        let parent_rec = parent_ref & 0x0000_FFFF_FFFF_FFFF;
        let name_len = record[v + 0x40] as usize;
        let ns = record[v + 0x41];
        if name_len == 0 || v + 0x42 + name_len * 2 > v + len {
            continue;
        }
        let u16s: Vec<u16> = record[v + 0x42..v + 0x42 + name_len * 2]
            .chunks_exact(2)
            .map(|c| u16::from_le_bytes([c[0], c[1]]))
            .collect();
        let name = String::from_utf16_lossy(&u16s);
        if name == "." || name == ".." || parent_rec == record_number {
            continue;
        }
        // POSIX(3) / Win32(1) 优先于纯 DOS 短名(2)
        let rank = if ns == 2 { 1 } else { 0 };
        candidates.push((rank, parent_rec, name));
    }
    candidates.sort_by_key(|c| c.0);
    for (_, parent_rec, name) in candidates {
        if let Ok(parent_path) = reconstruct_path_for_record(io, parent_rec, depth + 1) {
            let candidate = if parent_path == "/" {
                format!("/{name}")
            } else {
                format!("{parent_path}/{name}")
            };
            if let Ok(resolved) = write::resolve_path_to_record_number_io(io, &candidate) {
                if resolved == record_number {
                    return Ok(candidate);
                }
            }
        }
    }
    Err(NtfsError::not_found(format!(
        "no active directory path resolves to MFT record {record_number}"
    )))
}

pub(crate) fn with_mapping_capacity_retry<T: BlockIo + ?Sized, R>(
    io: &mut T,
    path_str: &str,
    op: impl FnMut(&mut T) -> Result<R, NtfsError>,
) -> Result<R, NtfsError> {
    let rec = write::resolve_path_to_record_number_io(io, path_str)?;
    with_mapping_capacity_retry_record(io, rec, op)
}

pub(crate) fn with_mapping_capacity_retry_record<T: BlockIo + ?Sized, R>(
    io: &mut T,
    record_number: u64,
    mut op: impl FnMut(&mut T) -> Result<R, NtfsError>,
) -> Result<R, NtfsError> {
    const MAX_EXPAND_ROUNDS: usize = 4;
    let mut rounds = 0;
    loop {
        match op(io) {
            Ok(res) => return Ok(res),
            Err(e) if e.message().contains("exceed attr capacity") && rounds < MAX_EXPAND_ROUNDS => {
                rounds += 1;
                expand_nonresident_data_mapping_capacity_record(io, record_number)?;
            }
            Err(e) => return Err(e),
        }
    }
}

fn expand_nonresident_data_mapping_capacity_record<T: BlockIo + ?Sized>(
    io: &mut T,
    rec: u64,
) -> Result<(), NtfsError> {
    mft_io::update_mft_record_io(io, rec, |record| {
        let loc = fs_ntfs::attr_io::find_attribute(record, AttrType::Data, None)
            .ok_or_else(|| NtfsError::not_found("unnamed $DATA attribute not found"))?;
        if loc.is_resident {
            return Err(NtfsError::io("$DATA is resident"));
        }
        let attr_start = loc.attr_offset;
        let flags = u16::from_le_bytes([record[attr_start + 12], record[attr_start + 13]]);
        if flags != 0 {
            return Err(NtfsError::refused("cannot resize transformed $DATA"));
        }
        let mapping_off = loc
            .non_resident_mapping_pairs_offset
            .ok_or_else(|| NtfsError::io("missing mapping_pairs_offset"))?
            as usize;
        let old_mapping_cap = loc.attr_length.saturating_sub(mapping_off);
        let bytes_used = u32::from_le_bytes([
            record[0x18],
            record[0x19],
            record[0x1A],
            record[0x1B],
        ]) as usize;
        let bytes_allocated = u32::from_le_bytes([
            record[0x1C],
            record[0x1D],
            record[0x1E],
            record[0x1F],
        ]) as usize;
        let avail = bytes_allocated.saturating_sub(bytes_used);
        let grow_by = ((avail / 8) * 8).min(512);
        if grow_by < 8 {
            return Err(NtfsError::no_space(
                "no space left in MFT record to expand $DATA mapping_pairs",
            ));
        }

        let cur_mapping = &record[attr_start + mapping_off..attr_start + loc.attr_length];
        let runs = data_runs::decode_runs(cur_mapping)?;
        let mut padded_mapping = data_runs::encode_runs(&runs)?;
        let target_mapping_len = (old_mapping_cap + grow_by).max((padded_mapping.len() + 7) & !7);
        padded_mapping.resize(target_mapping_len, 0);

        let last_vcn = i64::from_le_bytes([
            record[attr_start + 24],
            record[attr_start + 25],
            record[attr_start + 26],
            record[attr_start + 27],
            record[attr_start + 28],
            record[attr_start + 29],
            record[attr_start + 30],
            record[attr_start + 31],
        ]);
        let allocated_len = u64::from_le_bytes([
            record[attr_start + 40],
            record[attr_start + 41],
            record[attr_start + 42],
            record[attr_start + 43],
            record[attr_start + 44],
            record[attr_start + 45],
            record[attr_start + 46],
            record[attr_start + 47],
        ]);
        let data_len = u64::from_le_bytes([
            record[attr_start + 48],
            record[attr_start + 49],
            record[attr_start + 50],
            record[attr_start + 51],
            record[attr_start + 52],
            record[attr_start + 53],
            record[attr_start + 54],
            record[attr_start + 55],
        ]);
        let init_len = u64::from_le_bytes([
            record[attr_start + 56],
            record[attr_start + 57],
            record[attr_start + 58],
            record[attr_start + 59],
            record[attr_start + 60],
            record[attr_start + 61],
            record[attr_start + 62],
            record[attr_start + 63],
        ]);

        let replacement = record_build::build_nonresident_data_attribute(
            loc.attribute_id,
            data_len,
            allocated_len,
            init_len,
            last_vcn,
            &padded_mapping,
        )?;
        attr_resize::replace_attribute(record, attr_start, &replacement)
    })
}

/// 当单目录持续增长耗尽常驻 `$BITMAP:$I30` 默认位图宽度（如 8B = 64 个 INDX 块 / ~1175 文件）时，
/// 在目录 MFT 记录残余空间内自动扩展 `$BITMAP:$I30` 并重试目录插入/重命名操作，支撑单目录上万文件。
pub(crate) fn with_dir_bitmap_capacity_retry<T: BlockIo + ?Sized, R>(
    io: &mut T,
    dir_path: &str,
    mut op: impl FnMut(&mut T) -> Result<R, NtfsError>,
) -> Result<R, NtfsError> {
    const MAX_ROUNDS: usize = 3;
    let mut rounds = 0;
    loop {
        match op(io) {
            Ok(res) => return Ok(res),
            Err(e)
                if e.message().contains("resident bitmap growth required")
                    && rounds < MAX_ROUNDS =>
            {
                rounds += 1;
                expand_directory_bitmap_capacity(io, dir_path)?;
            }
            Err(e) => return Err(e),
        }
    }
}

fn expand_directory_bitmap_capacity<T: BlockIo + ?Sized>(
    io: &mut T,
    dir_path: &str,
) -> Result<(), NtfsError> {
    let rec = write::resolve_path_to_record_number_io(io, dir_path)?;
    mft_io::update_mft_record_io(io, rec, |record| {
        let loc = attr_io::find_attribute(record, AttrType::Bitmap, Some(fs_ntfs::mkfs::stream::I30))
            .ok_or_else(|| NtfsError::not_found("$Bitmap:$I30 attribute not found"))?;
        if !loc.is_resident {
            return Err(NtfsError::no_space(
                "non-resident $Bitmap:$I30 growth not supported",
            ));
        }
        let val_off = loc
            .resident_value_offset
            .ok_or_else(|| NtfsError::io("missing resident $Bitmap:$I30 value_offset"))?
            as usize;
        let old_len = loc.resident_value_length.unwrap_or(0) as usize;
        let val_start = loc.attr_offset + val_off;
        let val_end = val_start + old_len;
        if val_end > record.len() {
            return Err(NtfsError::io("$Bitmap:$I30 value runs past record"));
        }

        let bytes_used = u32::from_le_bytes([
            record[0x18],
            record[0x19],
            record[0x1A],
            record[0x1B],
        ]) as usize;
        let bytes_allocated = u32::from_le_bytes([
            record[0x1C],
            record[0x1D],
            record[0x1E],
            record[0x1F],
        ]) as usize;
        let avail = bytes_allocated.saturating_sub(bytes_used);
        // 每次按 8 字节（+64 个 INDX 块）按需增量扩充，避免一次性占用目录 MFT 记录过多残余空间
        let grow_by = ((avail / 8) * 8).min(8);
        if grow_by < 8 {
            return Err(NtfsError::no_space(
                "no space left in directory MFT record to expand $Bitmap:$I30",
            ));
        }

        let mut new_val = Vec::with_capacity(old_len + grow_by);
        new_val.extend_from_slice(&record[val_start..val_end]);
        new_val.resize(old_len + grow_by, 0);

        let mut replacement = record_build::build_named_resident_data_attribute(
            loc.attribute_id,
            fs_ntfs::mkfs::stream::I30,
            &new_val,
        )?;
        // 复用命名常驻属性字节布局构造，将属性头 type_code 从 $DATA (0x80) 改为 $BITMAP (0xB0)
        replacement[0..4].copy_from_slice(&(AttrType::Bitmap as u32).to_le_bytes());
        attr_resize::replace_attribute(record, loc.attr_offset, &replacement)
    })
}
