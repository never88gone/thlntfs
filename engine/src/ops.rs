use std::ffi::{c_char, c_int, c_void};

use fs_ntfs::attr_io::AttrType;
use fs_ntfs::read::{self, Stat};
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
        match write::write_at_io(&mut *io, path_str, offset, data) {
            Ok(written) => written as i64,
            Err(e) => {
                set_ntfs_error(&e);
                -1
            }
        }
    })
}
