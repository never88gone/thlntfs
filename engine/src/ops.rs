use std::ffi::{c_char, c_int, c_void};

use fs_ntfs::attr_io::AttrType;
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
    DirentCb, ThlntfsAttr, ThlntfsDirent, ThlntfsVolume,
    THLNTFS_FT_DIR, THLNTFS_FT_FILE, THLNTFS_FT_SYMLINK, THLNTFS_NAME_MAX_BYTES,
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

fn fill_dirent(record_number: u64, is_dir: bool, name: &str) -> ThlntfsDirent {
    let mut entry = ThlntfsDirent {
        record_number,
        file_type: if is_dir { THLNTFS_FT_DIR } else { THLNTFS_FT_FILE },
        _pad: 0,
        name_len: 0,
        name: [0; THLNTFS_NAME_MAX_BYTES],
    };
    entry.name_len = copy_str_to_c(name, &mut entry.name);
    entry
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
        let upcase = match UpcaseTable::load_io(&mut *io) {
            Ok(u) => u,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };

        // 优先精确匹配，其次 NTFS 大小写不敏感匹配
        let found = entries
            .iter()
            .filter(|e| read::listed_to_hosts(e))
            .find(|e| e.name == target_name)
            .or_else(|| {
                entries
                    .iter()
                    .filter(|e| read::listed_to_hosts(e))
                    .find(|e| names_equal_ntfs(&upcase, &e.name, target_name))
            });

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

        if !out_entry.is_null() {
            unsafe {
                *out_entry = fill_dirent(matched.record_number, stat.is_dir, &matched.name);
            }
        }
        if !out_attr.is_null() {
            unsafe {
                *out_attr = stat_to_attr(matched.record_number, vol_ref.cluster_size, &stat);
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
        unsafe {
            *out_attr = stat_to_attr(record_number, vol_ref.cluster_size, &stat);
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
        // 必须先释放卷互斥锁再触发 C/Swift 回调，防止回调调用 thlntfs_stat_record 时不可重入死锁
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

pub(crate) fn with_mapping_capacity_retry<T: BlockIo + ?Sized, R>(
    io: &mut T,
    path_str: &str,
    mut op: impl FnMut(&mut T) -> Result<R, NtfsError>,
) -> Result<R, NtfsError> {
    match op(io) {
        Ok(res) => Ok(res),
        Err(e) if e.message().contains("exceed attr capacity") => {
            expand_nonresident_data_mapping_capacity(io, path_str)?;
            op(io)
        }
        Err(e) => Err(e),
    }
}

fn expand_nonresident_data_mapping_capacity<T: BlockIo + ?Sized>(
    io: &mut T,
    path_str: &str,
) -> Result<(), NtfsError> {
    let rec = write::resolve_path_to_record_number_io(io, path_str)?;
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
        let grow_by = ((avail / 8) * 8).min(256);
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
