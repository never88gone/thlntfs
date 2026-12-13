use std::ffi::{c_char, c_int};

use fs_ntfs::block_io::BlockIo;
use fs_ntfs::fs_core_bridge::CoreDevice;
use fs_ntfs::fsck::{self, FsckOptions};
use fs_ntfs::mkfs;
use fs_ntfs::read;
use fs_ntfs::write::{self, FileTimes};

use crate::ops::{stat_to_attr, unix_sec_to_nt, with_mapping_capacity_retry};
use crate::{
    build_cached_device, cstr_to_str, ffi_guard, set_error, set_ntfs_error,
    ThlntfsAttr, ThlntfsBlockdevCfg, ThlntfsVolume,
};

#[no_mangle]
pub extern "C" fn thlntfs_create_item(
    vol: *mut ThlntfsVolume,
    parent_path: *const c_char,
    name: *const c_char,
    is_dir: bool,
    out_attr: *mut ThlntfsAttr,
) -> i64 {
    ffi_guard(-1, || {
        if vol.is_null() {
            set_error(libc::EINVAL, "null volume handle");
            return -1;
        }
        let Ok(parent_str) = (unsafe { cstr_to_str(parent_path, "parent_path") }) else {
            return -1;
        };
        let Ok(name_str) = (unsafe { cstr_to_str(name, "name") }) else {
            return -1;
        };
        let vol_ref = unsafe { &*vol };
        if vol_ref.readonly {
            set_error(libc::EROFS, "volume mounted read-only");
            return -1;
        }
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };
        let rec = match if is_dir {
            write::mkdir_io(&mut *io, parent_str, name_str)
        } else {
            write::create_file_io(&mut *io, parent_str, name_str)
        } {
            Ok(rn) => rn,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        if !out_attr.is_null() {
            if let Ok(stat) = read::read_stat(&mut *io, rec) {
                unsafe {
                    *out_attr = stat_to_attr(rec, vol_ref.cluster_size, &stat);
                }
            }
        }
        rec as i64
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_remove_item(
    vol: *mut ThlntfsVolume,
    path: *const c_char,
    is_dir: bool,
) -> c_int {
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
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };
        let res = if is_dir {
            write::rmdir_io(&mut *io, path_str)
        } else {
            write::unlink_io(&mut *io, path_str)
        };
        match res {
            Ok(()) => 0,
            Err(e) => {
                set_ntfs_error(&e);
                -1
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_rename_item(
    vol: *mut ThlntfsVolume,
    old_path: *const c_char,
    new_basename: *const c_char,
    replace_existing: bool,
) -> c_int {
    ffi_guard(-1, || {
        if vol.is_null() {
            set_error(libc::EINVAL, "null volume handle");
            return -1;
        }
        let Ok(old_str) = (unsafe { cstr_to_str(old_path, "old_path") }) else {
            return -1;
        };
        let Ok(new_str) = (unsafe { cstr_to_str(new_basename, "new_basename") }) else {
            return -1;
        };
        let vol_ref = unsafe { &*vol };
        if vol_ref.readonly {
            set_error(libc::EROFS, "volume mounted read-only");
            return -1;
        }
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };
        match write::rename_replace_io(&mut *io, old_str, new_str, replace_existing) {
            Ok(()) => 0,
            Err(e) if replace_existing && e.message().contains("$INDEX_ALLOCATION") => {
                // rust-fs-ntfs 在已分配 $INDEX_ALLOCATION 的目录中已支持变长 rename_io，
                // 但 replace_existing_dest_io 仍保留过时的前置拒绝检查；这里在严格校验类型匹配后先移除旧目标再重命名。
                let parent = match old_str.rfind('/') {
                    Some(0) | None => "/",
                    Some(pos) => &old_str[..pos],
                };
                let dest_path = if parent == "/" {
                    format!("/{new_str}")
                } else {
                    format!("{parent}/{new_str}")
                };
                let fallback_res: Result<(), fs_ntfs::error::Error> = (|| {
                    let src_rec = write::resolve_path_to_record_number_io(&mut *io, old_str)?;
                    let dst_rec = write::resolve_path_to_record_number_io(&mut *io, &dest_path)?;
                    if src_rec == dst_rec {
                        return Ok(());
                    }
                    let src_stat = read::read_stat(&mut *io, src_rec)?;
                    let dst_stat = read::read_stat(&mut *io, dst_rec)?;
                    if !src_stat.is_dir && dst_stat.is_dir {
                        return Err(fs_ntfs::error::Error::is_directory("destination is a directory"));
                    }
                    if src_stat.is_dir && !dst_stat.is_dir {
                        return Err(fs_ntfs::error::Error::not_directory("destination is not a directory"));
                    }
                    if dst_stat.is_dir {
                        write::rmdir_io(&mut *io, &dest_path)?;
                    } else {
                        write::unlink_io(&mut *io, &dest_path)?;
                    }
                    write::rename_io(&mut *io, old_str, new_str)
                })();
                match fallback_res {
                    Ok(()) => 0,
                    Err(fb_err) => {
                        set_ntfs_error(&fb_err);
                        -1
                    }
                }
            }
            Err(e) => {
                set_ntfs_error(&e);
                -1
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_truncate_path(
    vol: *mut ThlntfsVolume,
    path: *const c_char,
    new_size: u64,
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
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };
        match with_mapping_capacity_retry(&mut *io, path_str, |dev| {
            write::truncate_io(dev, path_str, new_size)
        }) {
            Ok(n) => n as i64,
            Err(e) => {
                set_ntfs_error(&e);
                -1
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_set_times_path(
    vol: *mut ThlntfsVolume,
    path: *const c_char,
    atime_sec: *const i64,
    mtime_sec: *const i64,
    ctime_sec: *const i64,
    crtime_sec: *const i64,
) -> c_int {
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
        let times = FileTimes {
            creation: unsafe { crtime_sec.as_ref() }.map(|&v| unix_sec_to_nt(v)),
            modification: unsafe { mtime_sec.as_ref() }.map(|&v| unix_sec_to_nt(v)),
            mft_record_modification: unsafe { ctime_sec.as_ref() }.map(|&v| unix_sec_to_nt(v)),
            access: unsafe { atime_sec.as_ref() }.map(|&v| unix_sec_to_nt(v)),
        };
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };
        match write::set_times_io(&mut *io, path_str, times) {
            Ok(()) => 0,
            Err(e) => {
                set_ntfs_error(&e);
                -1
            }
        }
    })
}

fn decode_reparse_print_name(tag: u32, data: &[u8]) -> Option<String> {
    let (header_len, off_idx, len_idx) = match tag {
        0xA000_000C => (12usize, 4usize, 6usize), // SYMLINK
        0xA000_0003 => (8usize, 4usize, 6usize),  // MOUNT_POINT
        _ => return None,
    };
    if data.len() < header_len {
        return None;
    }
    let name_off = u16::from_le_bytes([data[off_idx], data[off_idx + 1]]) as usize;
    let name_len = u16::from_le_bytes([data[len_idx], data[len_idx + 1]]) as usize;
    let start = header_len.checked_add(name_off)?;
    let end = start.checked_add(name_len)?;
    let raw = data.get(start..end)?;
    if raw.is_empty() || raw.len() % 2 != 0 {
        return None;
    }
    let u16s: Vec<u16> = raw
        .chunks_exact(2)
        .map(|c| u16::from_le_bytes([c[0], c[1]]))
        .collect();
    Some(String::from_utf16_lossy(&u16s))
}

#[no_mangle]
pub extern "C" fn thlntfs_readlink_path(
    vol: *mut ThlntfsVolume,
    path: *const c_char,
    out_buf: *mut c_char,
    out_buf_len: usize,
) -> c_int {
    ffi_guard(-1, || {
        if vol.is_null() || out_buf.is_null() || out_buf_len == 0 {
            set_error(libc::EINVAL, "invalid argument for readlink");
            return -1;
        }
        let Ok(path_str) = (unsafe { cstr_to_str(path, "path") }) else {
            return -1;
        };
        let vol_ref = unsafe { &*vol };
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };
        let rp = match write::read_reparse_point_io(&mut *io, path_str) {
            Ok(Some(rp)) => rp,
            Ok(None) => {
                set_error(libc::EINVAL, "not a reparse point");
                return -1;
            }
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        let Some(target) = decode_reparse_print_name(rp.reparse_tag, &rp.data) else {
            set_error(libc::EINVAL, "reparse point has no printable target");
            return -1;
        };
        let stripped = target.strip_prefix(r"\??\").unwrap_or(&target);
        let bytes = stripped.as_bytes();
        if bytes.len() + 1 > out_buf_len {
            set_error(libc::ERANGE, "target buffer too small");
            return -1;
        }
        unsafe {
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), out_buf as *mut u8, bytes.len());
            *out_buf.add(bytes.len()) = 0;
        }
        bytes.len() as c_int
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_fsck(
    cfg: *const ThlntfsBlockdevCfg,
    clear_dirty: bool,
    out_dirty_cleared: *mut u8,
) -> c_int {
    ffi_guard(-1, || {
        if cfg.is_null() {
            set_error(libc::EINVAL, "null cfg");
            return -1;
        }
        let cfg_ref = unsafe { &*cfg };
        let cached = match build_cached_device(cfg_ref, true) {
            Ok(d) => d,
            Err(e) => {
                set_error(libc::EINVAL, e);
                return -1;
            }
        };
        let mut io = CoreDevice::new(cached);
        let opts = FsckOptions { clear_dirty };
        match fsck::fsck_io_with(&mut io, opts, None) {
            Ok(report) => {
                if !out_dirty_cleared.is_null() {
                    unsafe {
                        *out_dirty_cleared = if report.dirty_cleared { 1 } else { 0 };
                    }
                }
                let _ = io.sync();
                0
            }
            Err(e) => {
                set_ntfs_error(&e);
                -1
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_mkfs(
    cfg: *const ThlntfsBlockdevCfg,
    cluster_size: u32,
    label: *const c_char,
) -> c_int {
    ffi_guard(-1, || {
        if cfg.is_null() {
            set_error(libc::EINVAL, "null cfg");
            return -1;
        }
        let cfg_ref = unsafe { &*cfg };
        let label_opt = if label.is_null() {
            None
        } else {
            match unsafe { cstr_to_str(label, "label") } {
                Ok(s) if !s.is_empty() => Some(s),
                Ok(_) => None,
                Err(()) => return -1,
            }
        };
        let cached = match build_cached_device(cfg_ref, true) {
            Ok(d) => d,
            Err(e) => {
                set_error(libc::EINVAL, e);
                return -1;
            }
        };
        let mut io = CoreDevice::new(cached);
        let csz = if cluster_size == 0 { 4096 } else { cluster_size };
        match mkfs::format_filesystem(&mut io, cfg_ref.size_bytes, csz, 4096, label_opt, None) {
            Ok(()) => {
                let _ = io.sync();
                0
            }
            Err(e) => {
                set_ntfs_error(&e);
                -1
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_set_volume_label(
    vol: *mut ThlntfsVolume,
    new_label: *const c_char,
) -> c_int {
    ffi_guard(-1, || {
        if vol.is_null() {
            set_error(libc::EINVAL, "null volume handle");
            return -1;
        }
        let Ok(label_str) = (unsafe { cstr_to_str(new_label, "new_label") }) else {
            return -1;
        };
        let vol_ref = unsafe { &*vol };
        if vol_ref.readonly {
            set_error(libc::EROFS, "volume mounted read-only");
            return -1;
        }
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };
        match write::set_volume_label_io(&mut *io, label_str) {
            Ok(()) => {
                let _ = io.sync();
                0
            }
            Err(e) => {
                set_ntfs_error(&e);
                -1
            }
        }
    })
}
