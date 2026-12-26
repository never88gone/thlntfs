use std::ffi::{c_char, c_int};

use fs_ntfs::attr_io::{self, AttrType};
use fs_ntfs::block_io::BlockIo;
use fs_ntfs::error::Error as NtfsError;
use fs_ntfs::fs_core_bridge::CoreDevice;
use fs_ntfs::fsck::{self, FsckOptions};
use fs_ntfs::mft_io;
use fs_ntfs::mkfs;
use fs_ntfs::read;
use fs_ntfs::write::{self, FileTimes};

use crate::ops::{
    resolve_record_to_valid_path_io, stat_to_attr_with_io, unix_sec_to_nt,
    with_dir_bitmap_capacity_retry, with_mapping_capacity_retry,
    with_mapping_capacity_retry_record,
};
use crate::{
    build_cached_device, cstr_to_str, ffi_guard, set_error, set_ntfs_error,
    ThlntfsAttr, ThlntfsBlockdevCfg, ThlntfsVolume,
};

fn optional_cstr<'a>(ptr: *const c_char, label: &str) -> Result<Option<&'a str>, ()> {
    if ptr.is_null() {
        return Ok(None);
    }
    unsafe { cstr_to_str(ptr, label) }.map(Some)
}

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
        let rec = match with_dir_bitmap_capacity_retry(&mut *io, parent_str, |dev| {
            if is_dir {
                write::mkdir_io(dev, parent_str, name_str)
            } else {
                write::create_file_io(dev, parent_str, name_str)
            }
        }) {
            Ok(rn) => rn,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        if !out_attr.is_null() {
            if let Ok(stat) = read::read_stat(&mut *io, rec) {
                let built = stat_to_attr_with_io(&mut *io, rec, vol_ref.cluster_size, &stat);
                unsafe {
                    *out_attr = built;
                }
            }
        }
        rec as i64
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_create_symlink(
    vol: *mut ThlntfsVolume,
    parent_path: *const c_char,
    name: *const c_char,
    target: *const c_char,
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
        let Ok(target_str) = (unsafe { cstr_to_str(target, "target") }) else {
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
        let relative = !target_str.starts_with('/');
        let rec = match with_dir_bitmap_capacity_retry(&mut *io, parent_str, |dev| {
            write::create_symlink_io(dev, parent_str, name_str, target_str, relative)
        }) {
            Ok(rn) => rn,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        if !out_attr.is_null() {
            if let Ok(stat) = read::read_stat(&mut *io, rec) {
                let built = stat_to_attr_with_io(&mut *io, rec, vol_ref.cluster_size, &stat);
                unsafe {
                    *out_attr = built;
                }
            }
        }
        rec as i64
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_create_link(
    vol: *mut ThlntfsVolume,
    target_record: u64,
    existing_path: *const c_char,
    new_parent_path: *const c_char,
    new_name: *const c_char,
    out_attr: *mut ThlntfsAttr,
) -> i64 {
    ffi_guard(-1, || {
        if vol.is_null() {
            set_error(libc::EINVAL, "null volume handle");
            return -1;
        }
        let Ok(hint_opt) = optional_cstr(existing_path, "existing_path") else {
            return -1;
        };
        let Ok(parent_str) = (unsafe { cstr_to_str(new_parent_path, "new_parent_path") }) else {
            return -1;
        };
        let Ok(name_str) = (unsafe { cstr_to_str(new_name, "new_name") }) else {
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
        let valid_existing = match resolve_record_to_valid_path_io(&mut *io, target_record, hint_opt) {
            Ok(p) => p,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        if let Err(e) = with_dir_bitmap_capacity_retry(&mut *io, parent_str, |dev| {
            write::link_io(dev, &valid_existing, parent_str, name_str)
        }) {
            set_ntfs_error(&e);
            return -1;
        }
        if !out_attr.is_null() {
            if let Ok(stat) = read::read_stat(&mut *io, target_record) {
                let built = stat_to_attr_with_io(&mut *io, target_record, vol_ref.cluster_size, &stat);
                unsafe {
                    *out_attr = built;
                }
            }
        }
        target_record as i64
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

fn rename_in_same_dir_io<T: BlockIo + ?Sized>(
    io: &mut T,
    old_str: &str,
    new_str: &str,
    replace_existing: bool,
) -> Result<(), NtfsError> {
    let parent_dir = split_parent_dir(old_str);
    match with_dir_bitmap_capacity_retry(io, parent_dir, |dev| {
        write::rename_replace_io(dev, old_str, new_str, replace_existing)
    }) {
        Ok(()) => Ok(()),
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
            let src_rec = write::resolve_path_to_record_number_io(io, old_str)?;
            let dst_rec = write::resolve_path_to_record_number_io(io, &dest_path)?;
            if src_rec == dst_rec {
                return Ok(());
            }
            let src_stat = read::read_stat(io, src_rec)?;
            let dst_stat = read::read_stat(io, dst_rec)?;
            if !src_stat.is_dir && dst_stat.is_dir {
                return Err(NtfsError::is_directory("destination is a directory"));
            }
            if src_stat.is_dir && !dst_stat.is_dir {
                return Err(NtfsError::not_directory("destination is not a directory"));
            }
            if dst_stat.is_dir {
                write::rmdir_io(io, &dest_path)?;
            } else {
                write::unlink_io(io, &dest_path)?;
            }
            with_dir_bitmap_capacity_retry(io, parent_dir, |dev| write::rename_io(dev, old_str, new_str))
        }
        Err(e) => Err(e),
    }
}

fn join_parent_child(parent: &str, name: &str) -> String {
    if parent == "/" {
        format!("/{name}")
    } else {
        format!("{}/{name}", parent.trim_end_matches('/'))
    }
}

fn split_parent_dir(path: &str) -> &str {
    match path.rfind('/') {
        Some(0) | None => "/",
        Some(pos) => &path[..pos],
    }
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
        match rename_in_same_dir_io(&mut *io, old_str, new_str, replace_existing) {
            Ok(()) => 0,
            Err(e) => {
                set_ntfs_error(&e);
                -1
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_move_item(
    vol: *mut ThlntfsVolume,
    old_path: *const c_char,
    new_parent_path: *const c_char,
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
        let Ok(new_parent_str) = (unsafe { cstr_to_str(new_parent_path, "new_parent_path") }) else {
            return -1;
        };
        let Ok(new_base_str) = (unsafe { cstr_to_str(new_basename, "new_basename") }) else {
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

        let src_parent_str = split_parent_dir(old_str);
        let src_parent_rec = match write::resolve_path_to_record_number_io(&mut *io, src_parent_str) {
            Ok(r) => r,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        let dst_parent_rec = match write::resolve_path_to_record_number_io(&mut *io, new_parent_str) {
            Ok(r) => r,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };

        if src_parent_rec == dst_parent_rec {
            match rename_in_same_dir_io(&mut *io, old_str, new_base_str, replace_existing) {
                Ok(()) => return 0,
                Err(e) => {
                    set_ntfs_error(&e);
                    return -1;
                }
            }
        }

        let src_rec = match write::resolve_path_to_record_number_io(&mut *io, old_str) {
            Ok(r) => r,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        let src_stat = match read::read_stat(&mut *io, src_rec) {
            Ok(s) => s,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        // 预检目标父目录合法性
        let (_, dst_parent_record) = match mft_io::read_mft_record_io(&mut *io, dst_parent_rec) {
            Ok(r) => r,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        if mft_io::record_flags(&dst_parent_record) & mft_io::MFT_FLAG_DIRECTORY == 0 {
            set_error(libc::ENOTDIR, "destination parent is not a directory");
            return -1;
        }

        if src_stat.is_dir {
            match move_directory_cross_dir_io(
                &mut *io,
                old_str,
                src_rec,
                new_parent_str,
                dst_parent_rec,
                new_base_str,
                replace_existing,
            ) {
                Ok(()) => return 0,
                Err(e) => {
                    set_ntfs_error(&e);
                    return -1;
                }
            }
        }

        match move_regular_item_cross_dir_io(
            &mut *io,
            old_str,
            src_rec,
            &src_stat,
            new_parent_str,
            new_base_str,
            replace_existing,
        ) {
            Ok(()) => 0,
            Err(e) => {
                set_ntfs_error(&e);
                -1
            }
        }
    })
}

fn is_descendant_of<T: BlockIo + ?Sized>(
    io: &mut T,
    mut current_rec: u64,
    ancestor_rec: u64,
) -> Result<bool, NtfsError> {
    for _ in 0..64 {
        if current_rec == ancestor_rec {
            return Ok(true);
        }
        if current_rec == crate::THLNTFS_ROOT_RECORD {
            return Ok(false);
        }
        let (_, rec_bytes) = mft_io::read_mft_record_io(io, current_rec)?;
        let mut parent_found = None;
        for loc in attr_io::iter_attributes(&rec_bytes) {
            if loc.type_code != AttrType::FileName as u32 || !loc.is_resident {
                continue;
            }
            if let Some(val_off) = loc.resident_value_offset {
                let v = loc.attr_offset + val_off as usize;
                let len = loc.resident_value_length.unwrap_or(0) as usize;
                if len >= 0x42 && v + len <= rec_bytes.len() {
                    let p_rec = u64::from_le_bytes(
                        rec_bytes[v..v + 8]
                            .try_into()
                            .map_err(|_| NtfsError::io("bad parent ref"))?,
                    ) & 0x0000_FFFF_FFFF_FFFF;
                    if p_rec != current_rec {
                        parent_found = Some(p_rec);
                        break;
                    }
                }
            }
        }
        match parent_found {
            Some(p) => current_rec = p,
            None => return Ok(false),
        }
    }
    Ok(false)
}

fn copy_and_unlink_regular_item_io<T: BlockIo + ?Sized>(
    io: &mut T,
    old_path: &str,
    src_rec: u64,
    src_stat: &read::Stat,
    new_parent_path: &str,
    new_base: &str,
) -> Result<(), NtfsError> {
    let dest_path = join_parent_child(new_parent_path, new_base);
    if src_stat.file_attributes & 0x0400 != 0 {
        let target = read_reparse_point_by_record(io, src_rec)?
            .and_then(|rp| decode_reparse_print_name(rp.reparse_tag, &rp.data))
            .map(|raw| normalize_symlink_target(&raw))
            .ok_or_else(|| NtfsError::io("cannot read symlink target during move"))?;
        let rel = !target.starts_with('/');
        with_dir_bitmap_capacity_retry(io, new_parent_path, |dev| {
            write::create_symlink_io(dev, new_parent_path, new_base, &target, rel)
        })?;
    } else {
        with_dir_bitmap_capacity_retry(io, new_parent_path, |dev| {
            write::create_file_io(dev, new_parent_path, new_base)
        })?;
        let mut offset = 0u64;
        const CHUNK: usize = 512 * 1024;
        while offset < src_stat.size {
            let want = ((src_stat.size - offset) as usize).min(CHUNK);
            let buf = read::read_attribute_range(io, src_rec, AttrType::Data, None, offset, want)?;
            if buf.is_empty() {
                break;
            }
            with_mapping_capacity_retry(io, &dest_path, |dev| {
                write::write_at_io(dev, &dest_path, offset, &buf)
            })?;
            offset += buf.len() as u64;
        }
    }
    let _ = write::set_times_io(
        io,
        &dest_path,
        FileTimes {
            creation: Some(src_stat.created_nt),
            modification: Some(src_stat.modified_nt),
            mft_record_modification: Some(src_stat.mft_modified_nt),
            access: Some(src_stat.accessed_nt),
        },
    );
    write::unlink_io(io, old_path)
}

fn move_regular_item_cross_dir_io<T: BlockIo + ?Sized>(
    io: &mut T,
    old_str: &str,
    src_rec: u64,
    src_stat: &read::Stat,
    new_parent_str: &str,
    new_base_str: &str,
    replace_existing: bool,
) -> Result<(), NtfsError> {
    let dest_path = join_parent_child(new_parent_str, new_base_str);
    if let Ok(dst_rec) = write::resolve_path_to_record_number_io(io, &dest_path) {
        if dst_rec == src_rec {
            return Ok(());
        }
        if !replace_existing {
            return Err(NtfsError::exists("destination already exists"));
        }
        let dst_stat = read::read_stat(io, dst_rec)?;
        if dst_stat.is_dir {
            return Err(NtfsError::is_directory("destination is a directory"));
        }
        write::unlink_io(io, &dest_path)?;
    }

    let (_, src_record) = mft_io::read_mft_record_io(io, src_rec)?;
    let has_attr_list = attr_io::find_attribute(&src_record, AttrType::AttributeList, None).is_some();
    let bytes_used = u32::from_le_bytes([src_record[0x18], src_record[0x19], src_record[0x1A], src_record[0x1B]]) as usize;
    let bytes_allocated = u32::from_le_bytes([src_record[0x1C], src_record[0x1D], src_record[0x1E], src_record[0x1F]]) as usize;
    let need_bytes = 96 + new_base_str.encode_utf16().count() * 2 + 24;

    if !has_attr_list && bytes_allocated.saturating_sub(bytes_used) >= need_bytes {
        with_dir_bitmap_capacity_retry(io, new_parent_str, |dev| {
            write::link_io(dev, old_str, new_parent_str, new_base_str)
        })?;
        if let Err(e) = write::unlink_io(io, old_str) {
            let _ = write::unlink_io(io, &dest_path);
            return Err(e);
        }
        return Ok(());
    }

    // 极端 MFT 记录满或含 $ATTRIBUTE_LIST 时在卷内拷贝搬迁
    copy_and_unlink_regular_item_io(io, old_str, src_rec, src_stat, new_parent_str, new_base_str)
}

fn move_directory_cross_dir_io<T: BlockIo + ?Sized>(
    io: &mut T,
    old_str: &str,
    src_rec: u64,
    new_parent_str: &str,
    dst_parent_rec: u64,
    new_base_str: &str,
    replace_existing: bool,
) -> Result<(), NtfsError> {
    if is_descendant_of(io, dst_parent_rec, src_rec)? {
        return Err(NtfsError::invalid(
            "cannot move directory into a subdirectory of itself",
        ));
    }

    let src_stat = read::read_stat(io, src_rec)?;
    let dest_path = join_parent_child(new_parent_str, new_base_str);
    if let Ok(dst_rec) = write::resolve_path_to_record_number_io(io, &dest_path) {
        if dst_rec == src_rec {
            return Ok(());
        }
        if !replace_existing {
            return Err(NtfsError::exists("destination already exists"));
        }
        let dst_stat = read::read_stat(io, dst_rec)?;
        if !dst_stat.is_dir {
            return Err(NtfsError::not_directory("destination is not a directory"));
        }
        write::rmdir_io(io, &dest_path)?;
    }

    let new_dir_rec = with_dir_bitmap_capacity_retry(io, new_parent_str, |dev| {
        write::mkdir_io(dev, new_parent_str, new_base_str)
    })?;
    let entries: Vec<_> = read::read_dir_entries(io, src_rec)?
        .into_iter()
        .filter(read::listed_to_hosts)
        .collect();

    for entry in entries {
        let child_old = join_parent_child(old_str, &entry.name);
        if entry.is_dir {
            move_directory_cross_dir_io(
                io,
                &child_old,
                entry.record_number,
                &dest_path,
                new_dir_rec,
                &entry.name,
                false,
            )?;
        } else {
            let child_stat = read::read_stat(io, entry.record_number)?;
            move_regular_item_cross_dir_io(
                io,
                &child_old,
                entry.record_number,
                &child_stat,
                &dest_path,
                &entry.name,
                false,
            )?;
        }
    }

    let _ = write::set_times_io(
        io,
        &dest_path,
        FileTimes {
            creation: Some(src_stat.created_nt),
            modification: Some(src_stat.modified_nt),
            mft_record_modification: Some(src_stat.mft_modified_nt),
            access: Some(src_stat.accessed_nt),
        },
    );
    write::rmdir_io(io, old_str)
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
pub extern "C" fn thlntfs_truncate_record(
    vol: *mut ThlntfsVolume,
    record_number: u64,
    fallback_path: *const c_char,
    new_size: u64,
) -> i64 {
    ffi_guard(-1, || {
        if vol.is_null() {
            set_error(libc::EINVAL, "null volume handle");
            return -1;
        }
        let Ok(hint_opt) = optional_cstr(fallback_path, "fallback_path") else {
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
        let valid_path = match resolve_record_to_valid_path_io(&mut *io, record_number, hint_opt) {
            Ok(p) => p,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        match with_mapping_capacity_retry_record(&mut *io, record_number, |dev| {
            write::truncate_io(dev, &valid_path, new_size)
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

#[no_mangle]
pub extern "C" fn thlntfs_set_times_record(
    vol: *mut ThlntfsVolume,
    record_number: u64,
    fallback_path: *const c_char,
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
        let Ok(hint_opt) = optional_cstr(fallback_path, "fallback_path") else {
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
        let valid_path = match resolve_record_to_valid_path_io(&mut *io, record_number, hint_opt) {
            Ok(p) => p,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        match write::set_times_io(&mut *io, &valid_path, times) {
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

fn normalize_symlink_target(raw_target: &str) -> String {
    let stripped = raw_target.strip_prefix(r"\??\").unwrap_or(raw_target);
    if let Some(unc) = stripped.strip_prefix(r"UNC\") {
        return format!("//{}", unc.replace('\\', "/"));
    }
    stripped.replace('\\', "/")
}

pub(crate) fn readlink_byte_len_by_record<T: BlockIo + ?Sized>(io: &mut T, rec: u64) -> Option<usize> {
    let rp = read_reparse_point_by_record(io, rec).ok()??;
    let raw = decode_reparse_print_name(rp.reparse_tag, &rp.data)?;
    Some(normalize_symlink_target(&raw).len())
}

fn read_reparse_point_by_record<T: BlockIo + ?Sized>(
    io: &mut T,
    rec: u64,
) -> Result<Option<write::ReparsePoint>, NtfsError> {
    let (_, record) = mft_io::read_mft_record_io(io, rec)?;
    let Some(loc) = attr_io::find_attribute(&record, AttrType::ReparsePoint, None) else {
        return Ok(None);
    };
    if !loc.is_resident {
        return Err(NtfsError::io("$REPARSE_POINT is non-resident"));
    }
    let val_off = loc.attr_offset
        + loc
            .resident_value_offset
            .ok_or_else(|| NtfsError::io("$REPARSE_POINT has no value_offset"))?
            as usize;
    let val_len = loc.resident_value_length.unwrap_or(0) as usize;
    if val_len < 8 || val_off.checked_add(val_len).is_none_or(|end| end > record.len()) {
        return Err(NtfsError::io("$REPARSE_POINT out of range"));
    }
    let buf = &record[val_off..val_off + val_len];
    let reparse_tag = u32::from_le_bytes([buf[0], buf[1], buf[2], buf[3]]);
    let data_len = u16::from_le_bytes([buf[4], buf[5]]) as usize;
    if 8 + data_len > val_len {
        return Err(NtfsError::io("$REPARSE_POINT data_length exceeds value"));
    }
    Ok(Some(write::ReparsePoint {
        reparse_tag,
        data: buf[8..8 + data_len].to_vec(),
    }))
}

fn write_reparse_target_to_c_buf(
    rp: write::ReparsePoint,
    out_buf: *mut c_char,
    out_buf_len: usize,
) -> c_int {
    let Some(raw_target) = decode_reparse_print_name(rp.reparse_tag, &rp.data) else {
        set_error(libc::EINVAL, "reparse point has no printable target");
        return -1;
    };
    let normalized = normalize_symlink_target(&raw_target);
    let bytes = normalized.as_bytes();
    if bytes.len() + 1 > out_buf_len {
        set_error(libc::ERANGE, "target buffer too small");
        return -1;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), out_buf as *mut u8, bytes.len());
        *out_buf.add(bytes.len()) = 0;
    }
    bytes.len() as c_int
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
        write_reparse_target_to_c_buf(rp, out_buf, out_buf_len)
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_readlink_record(
    vol: *mut ThlntfsVolume,
    record_number: u64,
    fallback_path: *const c_char,
    out_buf: *mut c_char,
    out_buf_len: usize,
) -> c_int {
    ffi_guard(-1, || {
        if vol.is_null() || out_buf.is_null() || out_buf_len == 0 {
            set_error(libc::EINVAL, "invalid argument for readlink_record");
            return -1;
        }
        if optional_cstr(fallback_path, "fallback_path").is_err() {
            return -1;
        }
        let vol_ref = unsafe { &*vol };
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };
        let rp = match read_reparse_point_by_record(&mut *io, record_number) {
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
        write_reparse_target_to_c_buf(rp, out_buf, out_buf_len)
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
