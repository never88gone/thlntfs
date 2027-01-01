use std::cell::RefCell;
use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::{Arc, Mutex};

use fs_core::{BlockDevice, BlockRead, CachingDevice, CallbackDevice};
use fs_ntfs::bitmap;
use fs_ntfs::block_io::BlockIo;
use fs_ntfs::error::Error as NtfsError;
use fs_ntfs::fs_core_bridge::CoreDevice;
use fs_ntfs::fsck;
use fs_ntfs::mft_bitmap;
use fs_ntfs::read::{self, VOLUME_IS_DIRTY};
use fs_ntfs::upcase::UpcaseTable;

mod mutations;
mod ops;
pub use mutations::*;
pub use ops::*;

pub const THLNTFS_ROOT_RECORD: u64 = 5;
pub const THLNTFS_NAME_MAX_BYTES: usize = 1024;
pub const THLNTFS_VOLUME_LABEL_BYTES: usize = 128;

pub const THLNTFS_FT_UNKNOWN: u8 = 0;
pub const THLNTFS_FT_FILE: u8 = 1;
pub const THLNTFS_FT_DIR: u8 = 2;
pub const THLNTFS_FT_SYMLINK: u8 = 3;

pub type ReadFn = Option<unsafe extern "C" fn(*mut c_void, u64, *mut u8, usize) -> c_int>;
pub type WriteFn = Option<unsafe extern "C" fn(*mut c_void, u64, *const u8, usize) -> c_int>;
pub type FlushFn = Option<unsafe extern "C" fn(*mut c_void) -> c_int>;
pub type DirentCb =
    Option<unsafe extern "C" fn(*mut c_void, *const ThlntfsDirent, u64) -> c_int>;
pub type DirentAttrCb = Option<
    unsafe extern "C" fn(*mut c_void, *const ThlntfsDirent, *const ThlntfsAttr, u64) -> c_int,
>;

#[repr(C)]
pub struct ThlntfsBlockdevCfg {
    pub read: ReadFn,
    pub write: WriteFn,
    pub flush: FlushFn,
    pub ctx: *mut c_void,
    pub size_bytes: u64,
    pub block_size: u32,
}

#[repr(C)]
pub struct ThlntfsProbeInfo {
    pub volume_name: [c_char; THLNTFS_VOLUME_LABEL_BYTES],
    pub serial_number: u64,
    pub total_size: u64,
    pub cluster_size: u32,
    pub bytes_per_sector: u32,
    pub ntfs_version_major: u16,
    pub ntfs_version_minor: u16,
    pub is_dirty: u8,
    pub _pad: [u8; 7],
}

#[repr(C)]
pub struct ThlntfsVolumeStats {
    pub volume_name: [c_char; THLNTFS_VOLUME_LABEL_BYTES],
    pub total_size: u64,
    pub total_clusters: u64,
    pub free_clusters: u64,
    pub total_files: u64,
    pub free_files: u64,
    pub cluster_size: u32,
    pub bytes_per_sector: u32,
    pub is_dirty: u8,
    pub is_readonly: u8,
    pub _pad: [u8; 6],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct ThlntfsAttr {
    pub record_number: u64,
    pub size: u64,
    pub alloc_size: u64,
    pub atime_sec: i64,
    pub mtime_sec: i64,
    pub ctime_sec: i64,
    pub crtime_sec: i64,
    pub atime_nsec: u32,
    pub mtime_nsec: u32,
    pub ctime_nsec: u32,
    pub crtime_nsec: u32,
    pub file_attributes: u32,
    pub mode: u16,
    pub link_count: u16,
    pub file_type: u8,
    pub _pad: [u8; 7],
}

#[repr(C)]
pub struct ThlntfsDirent {
    pub record_number: u64,
    pub file_type: u8,
    pub _pad: u8,
    pub name_len: u16,
    pub name: [c_char; THLNTFS_NAME_MAX_BYTES],
}

/// 卷上下文（受互斥锁保护，确保多线程 FSKit 回调下的元数据读写串行一致）
pub struct ThlntfsVolume {
    pub(crate) io: Mutex<CoreDevice<Arc<CachingDevice>>>,
    pub(crate) readonly: bool,
    pub(crate) cluster_size: u32,
    pub(crate) upcase: Option<UpcaseTable>,
}

thread_local! {
    static LAST_ERR_MSG: RefCell<CString> = RefCell::new(CString::new("").unwrap());
    static LAST_ERRNO: RefCell<c_int> = const { RefCell::new(0) };
}

pub(crate) fn clear_last_error() {
    LAST_ERRNO.with(|e| *e.borrow_mut() = 0);
}

pub(crate) fn set_error(errno: c_int, msg: impl AsRef<str>) {
    LAST_ERRNO.with(|e| *e.borrow_mut() = errno);
    let sanitized = msg.as_ref().replace('\0', " ");
    let cstr = CString::new(sanitized).unwrap_or_else(|_| CString::new("error").unwrap());
    LAST_ERR_MSG.with(|m| *m.borrow_mut() = cstr);
}

pub(crate) fn set_ntfs_error(err: &NtfsError) {
    set_error(err.errno(), err.message());
}

pub(crate) fn ffi_guard<T, F: FnOnce() -> T>(default_err: T, f: F) -> T {
    clear_last_error();
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(v) => v,
        Err(_) => {
            set_error(libc::EIO, "unexpected panic inside Rust NTFS engine");
            default_err
        }
    }
}

pub(crate) fn build_cached_device(
    cfg: &ThlntfsBlockdevCfg,
    allow_write: bool,
) -> Result<Arc<CachingDevice>, String> {
    let read_fn = cfg.read.ok_or_else(|| "missing read callback".to_string())?;
    if cfg.size_bytes == 0 {
        return Err("device size_bytes must be > 0".to_string());
    }
    let ctx_addr = cfg.ctx as usize;
    let read_cb: fs_core::ReadCb = Box::new(move |offset, buf| {
        let rc = unsafe { read_fn(ctx_addr as *mut c_void, offset, buf.as_mut_ptr(), buf.len()) };
        if rc == 0 {
            Ok(())
        } else {
            Err(std::io::Error::from_raw_os_error(rc))
        }
    });

    let write_cb: Option<fs_core::WriteCb> = if allow_write {
        cfg.write.map(|wfn| -> fs_core::WriteCb {
            Box::new(move |offset, buf| {
                let rc = unsafe { wfn(ctx_addr as *mut c_void, offset, buf.as_ptr(), buf.len()) };
                if rc == 0 {
                    Ok(())
                } else {
                    Err(std::io::Error::from_raw_os_error(rc))
                }
            })
        })
    } else {
        None
    };

    let flush_cb: Option<fs_core::FlushCb> = if allow_write {
        cfg.flush.map(|ffn| -> fs_core::FlushCb {
            Box::new(move || {
                let rc = unsafe { ffn(ctx_addr as *mut c_void) };
                if rc == 0 {
                    Ok(())
                } else {
                    Err(std::io::Error::from_raw_os_error(rc))
                }
            })
        })
    } else {
        None
    };

    let cb_dev: Arc<dyn BlockDevice> = Arc::new(CallbackDevice {
        size: cfg.size_bytes,
        read: read_cb,
        write: write_cb,
        flush: flush_cb,
    });
    let blk_sz = if cfg.block_size >= 512 && cfg.block_size.is_power_of_two() && cfg.block_size <= 65536 {
        cfg.block_size as u64
    } else {
        4096
    };
    let cap_blocks = 8192; // ~32 MiB LRU block cache (at 4 KiB blocks)
    if allow_write && cb_dev.is_writable() {
        Ok(CachingDevice::new(cb_dev, blk_sz, cap_blocks))
    } else {
        let ro_read: Arc<dyn BlockRead> = cb_dev;
        Ok(CachingDevice::read_only(ro_read, blk_sz, cap_blocks))
    }
}

pub(crate) fn copy_str_to_c<const N: usize>(src: &str, dst: &mut [c_char; N]) -> u16 {
    dst.fill(0);
    let bytes = src.as_bytes();
    let max_copy = N.saturating_sub(1).min(bytes.len());
    // 按 UTF-8 字符边界安全截断
    let mut len = max_copy;
    while len > 0 && !src.is_char_boundary(len) {
        len -= 1;
    }
    for (i, &b) in bytes[..len].iter().enumerate() {
        dst[i] = b as c_char;
    }
    len as u16
}

pub(crate) unsafe fn cstr_to_str<'a>(ptr: *const c_char, name: &str) -> Result<&'a str, ()> {
    if ptr.is_null() {
        set_error(libc::EINVAL, format!("null pointer for {name}"));
        return Err(());
    }
    CStr::from_ptr(ptr).to_str().map_err(|_| {
        set_error(libc::EINVAL, format!("invalid UTF-8 for {name}"));
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_last_error() -> *const c_char {
    LAST_ERR_MSG.with(|m| m.borrow().as_ptr())
}

#[no_mangle]
pub extern "C" fn thlntfs_last_errno() -> c_int {
    LAST_ERRNO.with(|e| *e.borrow())
}

#[no_mangle]
pub extern "C" fn thlntfs_probe(
    cfg: *const ThlntfsBlockdevCfg,
    out_info: *mut ThlntfsProbeInfo,
) -> c_int {
    ffi_guard(-1, || {
        if cfg.is_null() || out_info.is_null() {
            set_error(libc::EINVAL, "null cfg or out_info");
            return -1;
        }
        let cfg_ref = unsafe { &*cfg };
        let cached = match build_cached_device(cfg_ref, false) {
            Ok(d) => d,
            Err(e) => {
                set_error(libc::EINVAL, e);
                return -1;
            }
        };
        let mut io = CoreDevice::new(cached);
        let vi = match read::read_volume_info(&mut io) {
            Ok(v) => v,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        let out = unsafe { &mut *out_info };
        *out = ThlntfsProbeInfo {
            volume_name: [0; THLNTFS_VOLUME_LABEL_BYTES],
            serial_number: vi.serial_number,
            total_size: vi.total_size,
            cluster_size: vi.cluster_size,
            bytes_per_sector: u32::from(vi.bytes_per_sector),
            ntfs_version_major: u16::from(vi.version_major),
            ntfs_version_minor: u16::from(vi.version_minor),
            is_dirty: if vi.flags & VOLUME_IS_DIRTY != 0 { 1 } else { 0 },
            _pad: [0; 7],
        };
        copy_str_to_c(&vi.label, &mut out.volume_name);
        0
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_volume_mount(
    cfg: *const ThlntfsBlockdevCfg,
    read_only: bool,
    replay_log: bool,
) -> *mut ThlntfsVolume {
    ffi_guard(std::ptr::null_mut(), || {
        if cfg.is_null() {
            set_error(libc::EINVAL, "null cfg");
            return std::ptr::null_mut();
        }
        let cfg_ref = unsafe { &*cfg };
        let allow_write = !read_only && cfg_ref.write.is_some();
        let cached = match build_cached_device(cfg_ref, allow_write) {
            Ok(d) => d,
            Err(e) => {
                set_error(libc::EINVAL, e);
                return std::ptr::null_mut();
            }
        };
        let mut io = CoreDevice::new(cached);
        let vi = match read::read_volume_info(&mut io) {
            Ok(v) => v,
            Err(e) => {
                set_ntfs_error(&e);
                return std::ptr::null_mut();
            }
        };

        if allow_write {
            let prep = if replay_log {
                fsck::prepare_rw_mount_replaying_io(&mut io)
            } else {
                fsck::prepare_rw_mount_io(&mut io)
            };
            if let Err(e) = prep {
                set_ntfs_error(&e);
                return std::ptr::null_mut();
            }
            let _ = fsck::upgrade_volume_version_io(&mut io);
        }

        // 挂载时预加载 $UpCase 映射表（128 KiB），避免每次 lookup_in_dir 反复从块设备加载
        let upcase = UpcaseTable::load_io(&mut io).ok();

        let vol = Box::new(ThlntfsVolume {
            io: Mutex::new(io),
            readonly: !allow_write,
            cluster_size: vi.cluster_size,
            upcase,
        });
        Box::into_raw(vol)
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_volume_unmount(vol: *mut ThlntfsVolume) {
    ffi_guard((), || {
        if !vol.is_null() {
            let boxed = unsafe { Box::from_raw(vol) };
            if let Ok(mut io) = boxed.io.lock() {
                if !boxed.readonly {
                    let _ = io.sync();
                }
            };
        }
    });
}

#[no_mangle]
pub extern "C" fn thlntfs_volume_sync(vol: *mut ThlntfsVolume) -> c_int {
    ffi_guard(-1, || {
        if vol.is_null() {
            set_error(libc::EINVAL, "null volume handle");
            return -1;
        }
        let vol_ref = unsafe { &*vol };
        if vol_ref.readonly {
            return 0;
        }
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };
        match io.sync() {
            Ok(()) => 0,
            Err(e) => {
                set_error(libc::EIO, e);
                -1
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn thlntfs_volume_is_readonly(vol: *const ThlntfsVolume) -> bool {
    if vol.is_null() {
        return true;
    }
    unsafe { (*vol).readonly }
}

#[no_mangle]
pub extern "C" fn thlntfs_volume_stats(
    vol: *mut ThlntfsVolume,
    out_stats: *mut ThlntfsVolumeStats,
) -> c_int {
    ffi_guard(-1, || {
        if vol.is_null() || out_stats.is_null() {
            set_error(libc::EINVAL, "null vol or out_stats");
            return -1;
        }
        let vol_ref = unsafe { &*vol };
        let Ok(mut io) = vol_ref.io.lock() else {
            set_error(libc::EIO, "volume mutex poisoned");
            return -1;
        };
        let vi = match read::read_volume_info(&mut *io) {
            Ok(v) => v,
            Err(e) => {
                set_ntfs_error(&e);
                return -1;
            }
        };
        let free_clusters = bitmap::locate_bitmap_io(&mut *io)
            .and_then(|bm| bitmap::count_free_io(&mut *io, &bm))
            .unwrap_or(0)
            .min(vi.total_clusters);

        let (total_files, free_files) = match mft_bitmap::locate_io(&mut *io) {
            Ok(mbm) => {
                let total = mbm.total_bits();
                let free = mft_bitmap::count_free_io(&mut *io, &mbm).unwrap_or(0);
                (total, free)
            }
            Err(_) => (0, 0),
        };

        let out = unsafe { &mut *out_stats };
        *out = ThlntfsVolumeStats {
            volume_name: [0; THLNTFS_VOLUME_LABEL_BYTES],
            total_size: vi.total_size,
            total_clusters: vi.total_clusters,
            free_clusters,
            total_files,
            free_files,
            cluster_size: vi.cluster_size,
            bytes_per_sector: u32::from(vi.bytes_per_sector),
            is_dirty: if vi.flags & VOLUME_IS_DIRTY != 0 { 1 } else { 0 },
            is_readonly: if vol_ref.readonly { 1 } else { 0 },
            _pad: [0; 6],
        };
        copy_str_to_c(&vi.label, &mut out.volume_name);
        0
    })
}
