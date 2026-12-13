use std::ffi::{c_void, CStr, CString};
use std::sync::Mutex;

use thlntfs_ntfs::*;

struct MemDisk {
    data: Mutex<Vec<u8>>,
    flushes: Mutex<usize>,
}

impl MemDisk {
    fn new(size_bytes: usize) -> Self {
        Self {
            data: Mutex::new(vec![0u8; size_bytes]),
            flushes: Mutex::new(0),
        }
    }
}

unsafe extern "C" fn mem_read(
    ctx: *mut c_void,
    offset: u64,
    buf: *mut u8,
    len: usize,
) -> std::ffi::c_int {
    let disk = unsafe { &*(ctx as *const MemDisk) };
    let guard = disk.data.lock().unwrap();
    let start = offset as usize;
    let end = start.saturating_add(len);
    if end > guard.len() {
        return libc::EIO;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(guard[start..end].as_ptr(), buf, len);
    }
    0
}

unsafe extern "C" fn mem_write(
    ctx: *mut c_void,
    offset: u64,
    buf: *const u8,
    len: usize,
) -> std::ffi::c_int {
    let disk = unsafe { &*(ctx as *const MemDisk) };
    let mut guard = disk.data.lock().unwrap();
    let start = offset as usize;
    let end = start.saturating_add(len);
    if end > guard.len() {
        return libc::EIO;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(buf, guard[start..end].as_mut_ptr(), len);
    }
    0
}

unsafe extern "C" fn mem_flush(ctx: *mut c_void) -> std::ffi::c_int {
    let disk = unsafe { &*(ctx as *const MemDisk) };
    *disk.flushes.lock().unwrap() += 1;
    0
}

#[test]
fn full_ntfs_lifecycle_over_callbacks() {
    // 16 MiB 内存块设备
    let disk = Box::new(MemDisk::new(16 * 1024 * 1024));
    let disk_ptr = Box::into_raw(disk);
    let cfg = ThlntfsBlockdevCfg {
        read: Some(mem_read),
        write: Some(mem_write),
        flush: Some(mem_flush),
        ctx: disk_ptr as *mut c_void,
        size_bytes: (16 * 1024 * 1024) as u64,
        block_size: 4096,
    };

    // 1. 格式化为 NTFS
    let label = CString::new("THLNTFS_TEST").unwrap();
    assert_eq!(thlntfs_mkfs(&cfg, 4096, label.as_ptr()), 0);

    // 2. Probe 验证
    let mut probe = std::mem::MaybeUninit::<ThlntfsProbeInfo>::zeroed();
    assert_eq!(thlntfs_probe(&cfg, probe.as_mut_ptr()), 0);
    let probe = unsafe { probe.assume_init() };
    let probed_name = unsafe { CStr::from_ptr(probe.volume_name.as_ptr()) }
        .to_str()
        .unwrap();
    assert_eq!(probed_name, "THLNTFS_TEST");
    assert_eq!(probe.cluster_size, 4096);
    assert_eq!(probe.is_dirty, 0);

    // 3. RW 挂载
    let vol = thlntfs_volume_mount(&cfg, false, false);
    assert!(!vol.is_null(), "mount failed: {:?}", unsafe {
        CStr::from_ptr(thlntfs_last_error())
    });

    // 4. 创建目录与文件
    let root = CString::new("/").unwrap();
    let dir_name = CString::new("Documents").unwrap();
    let mut dir_attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    let dir_rec = thlntfs_create_item(
        vol,
        root.as_ptr(),
        dir_name.as_ptr(),
        true,
        dir_attr.as_mut_ptr(),
    );
    assert!(dir_rec > 5);

    let parent_dir = CString::new("/Documents").unwrap();
    let file_name = CString::new("hello.bin").unwrap();
    let mut file_attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    let file_rec = thlntfs_create_item(
        vol,
        parent_dir.as_ptr(),
        file_name.as_ptr(),
        false,
        file_attr.as_mut_ptr(),
    );
    assert!(file_rec > 5);

    // 5. 分片随机偏移写入并跨驻留上限扩容至非驻留 (10 KB)
    let file_path = CString::new("/Documents/hello.bin").unwrap();
    let chunk1 = vec![0xABu8; 4096];
    let chunk2 = vec![0xCDu8; 6144];
    assert_eq!(
        thlntfs_pwrite_path(vol, file_path.as_ptr(), 0, chunk1.as_ptr(), chunk1.len() as u64),
        4096
    );
    assert_eq!(
        thlntfs_pwrite_path(vol, file_path.as_ptr(), 4096, chunk2.as_ptr(), chunk2.len() as u64),
        6144
    );

    // 6. 读取校验
    let mut read_back = vec![0u8; 10240];
    let nread = thlntfs_read_record(
        vol,
        file_rec as u64,
        0,
        read_back.as_mut_ptr(),
        read_back.len() as u64,
    );
    assert_eq!(nread, 10240);
    assert_eq!(&read_back[..4096], &chunk1[..]);
    assert_eq!(&read_back[4096..], &chunk2[..]);

    // 7. 重命名、大小写不敏感查找与同步卸载
    let new_name = CString::new("renamed.bin").unwrap();
    assert_eq!(
        thlntfs_rename_item(vol, file_path.as_ptr(), new_name.as_ptr(), false),
        0
    );
    let lookup_ci = CString::new("RENAMED.BIN").unwrap();
    let mut found_entry = std::mem::MaybeUninit::<ThlntfsDirent>::zeroed();
    let mut found_attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    assert_eq!(
        thlntfs_lookup_in_dir(
            vol,
            dir_rec as u64,
            lookup_ci.as_ptr(),
            found_entry.as_mut_ptr(),
            found_attr.as_mut_ptr()
        ),
        0
    );
    let found_attr = unsafe { found_attr.assume_init() };
    assert_eq!(found_attr.size, 10240);

    // 7b. 测试删除文件与空目录
    let unlink_target = CString::new("todelete.txt").unwrap();
    let mut del_attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    assert!(thlntfs_create_item(vol, parent_dir.as_ptr(), unlink_target.as_ptr(), false, del_attr.as_mut_ptr()) > 5);
    let del_full = CString::new("/Documents/todelete.txt").unwrap();
    assert_eq!(thlntfs_remove_item(vol, del_full.as_ptr(), false), 0, "unlink failed: {:?}", unsafe { CStr::from_ptr(thlntfs_last_error()) });
    let mut chk_attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    assert_ne!(
        thlntfs_lookup_in_dir(vol, dir_rec as u64, unlink_target.as_ptr(), found_entry.as_mut_ptr(), chk_attr.as_mut_ptr()),
        0,
        "file must disappear after unlink"
    );
    let temp_dir_name = CString::new("EmptyDir").unwrap();
    assert!(thlntfs_create_item(vol, root.as_ptr(), temp_dir_name.as_ptr(), true, chk_attr.as_mut_ptr()) > 5);
    let temp_dir_full = CString::new("/EmptyDir").unwrap();
    assert_eq!(thlntfs_remove_item(vol, temp_dir_full.as_ptr(), true), 0, "rmdir failed: {:?}", unsafe { CStr::from_ptr(thlntfs_last_error()) });
    assert_ne!(
        thlntfs_lookup_in_dir(vol, THLNTFS_ROOT_RECORD, temp_dir_name.as_ptr(), found_entry.as_mut_ptr(), chk_attr.as_mut_ptr()),
        0,
        "dir must disappear after rmdir"
    );

    // 7c. 测试溢出至 $INDEX_ALLOCATION 的目录内变长原子覆盖替换
    let btree_dir_name = CString::new("BigBTreeDir").unwrap();
    assert!(thlntfs_create_item(vol, root.as_ptr(), btree_dir_name.as_ptr(), true, chk_attr.as_mut_ptr()) > 5);
    let btree_parent = CString::new("/BigBTreeDir").unwrap();
    for i in 0..24 {
        let fn_c = CString::new(format!("filler_entry_{i:02}.txt")).unwrap();
        assert!(thlntfs_create_item(vol, btree_parent.as_ptr(), fn_c.as_ptr(), false, chk_attr.as_mut_ptr()) > 5);
    }
    let src_atomic = CString::new("atomic_tmp.txt").unwrap();
    let dst_atomic = CString::new("atomic_target_long.txt").unwrap();
    assert!(thlntfs_create_item(vol, btree_parent.as_ptr(), src_atomic.as_ptr(), false, chk_attr.as_mut_ptr()) > 5);
    assert!(thlntfs_create_item(vol, btree_parent.as_ptr(), dst_atomic.as_ptr(), false, chk_attr.as_mut_ptr()) > 5);
    let src_atomic_full = CString::new("/BigBTreeDir/atomic_tmp.txt").unwrap();
    let new_data = b"ATOMIC_OVERWRITE_OK";
    assert_eq!(
        thlntfs_pwrite_path(vol, src_atomic_full.as_ptr(), 0, new_data.as_ptr(), new_data.len() as u64),
        new_data.len() as i64
    );
    assert_eq!(
        thlntfs_rename_item(vol, src_atomic_full.as_ptr(), dst_atomic.as_ptr(), true),
        0,
        "atomic replace in $INDEX_ALLOCATION dir failed: {:?}",
        unsafe { CStr::from_ptr(thlntfs_last_error()) }
    );

    // 8. 统计卷空间
    let mut stats = std::mem::MaybeUninit::<ThlntfsVolumeStats>::zeroed();
    assert_eq!(thlntfs_volume_stats(vol, stats.as_mut_ptr()), 0);
    let stats = unsafe { stats.assume_init() };
    assert!(stats.free_clusters > 0 && stats.free_clusters < stats.total_clusters);

    assert_eq!(thlntfs_volume_sync(vol), 0);
    thlntfs_volume_unmount(vol);

    // 9. 重新挂载验证持久化
    let vol2 = thlntfs_volume_mount(&cfg, true, false);
    assert!(!vol2.is_null());
    let mut verify_buf = vec![0u8; 10240];
    assert_eq!(
        thlntfs_read_record(vol2, found_attr.record_number, 0, verify_buf.as_mut_ptr(), 10240),
        10240
    );
    assert_eq!(&verify_buf[4096..], &chunk2[..]);
    thlntfs_volume_unmount(vol2);

    // 10. fsck 校验
    let mut dirty_cleared = 0u8;
    assert_eq!(thlntfs_fsck(&cfg, true, &mut dirty_cleared), 0);

    unsafe {
        drop(Box::from_raw(disk_ptr));
    }
}

#[test]
fn test_large_write_expands_data_mapping_capacity() {
    let disk_size = 96 * 1024 * 1024usize;
    let disk_ptr = Box::into_raw(Box::new(MemDisk::new(disk_size)));
    let cfg = ThlntfsBlockdevCfg {
        read: Some(mem_read),
        write: Some(mem_write),
        flush: Some(mem_flush),
        ctx: disk_ptr as *mut c_void,
        size_bytes: disk_size as u64,
        block_size: 4096,
    };

    let label = CString::new("BIGDISK").unwrap();
    assert_eq!(thlntfs_mkfs(&cfg, 4096, label.as_ptr()), 0);
    let vol = thlntfs_volume_mount(&cfg, false, false);
    assert!(!vol.is_null());

    let root = CString::new("/").unwrap();
    let fname = CString::new("large_72mb.bin").unwrap();
    let fpath = CString::new("/large_72mb.bin").unwrap();
    let mut attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    let rec = thlntfs_create_item(vol, root.as_ptr(), fname.as_ptr(), false, attr.as_mut_ptr());
    assert!(rec > 5);

    // 连续分块写入 72 MB，必经 64 MB 的 mapping_pairs 8 字节默认容量边界
    let chunk_size = 1024 * 1024usize;
    let mut buf = vec![0u8; chunk_size];
    for mb in 0..72u64 {
        buf[0..8].copy_from_slice(&mb.to_le_bytes());
        buf[chunk_size - 8..].copy_from_slice(&(mb ^ 0xA5A5_5A5A).to_le_bytes());
        let rc = thlntfs_pwrite_path(
            vol,
            fpath.as_ptr(),
            mb * chunk_size as u64,
            buf.as_ptr(),
            chunk_size as u64,
        );
        assert_eq!(
            rc,
            chunk_size as i64,
            "write failed at MB {mb}: {:?}",
            unsafe { CStr::from_ptr(thlntfs_last_error()) }
        );
    }
    assert_eq!(thlntfs_volume_sync(vol), 0);

    // 抽样校验 0MB / 64MB / 71MB 尾部数据完整性
    for mb in [0u64, 63, 64, 65, 71] {
        let mut rbuf = vec![0u8; chunk_size];
        assert_eq!(
            thlntfs_read_record(vol, rec as u64, mb * chunk_size as u64, rbuf.as_mut_ptr(), chunk_size as u64),
            chunk_size as i64
        );
        assert_eq!(&rbuf[0..8], &mb.to_le_bytes());
        assert_eq!(&rbuf[chunk_size - 8..], &(mb ^ 0xA5A5_5A5A).to_le_bytes());
    }

    thlntfs_volume_unmount(vol);
    let mut dirty = 0u8;
    assert_eq!(thlntfs_fsck(&cfg, false, &mut dirty), 0);

    unsafe {
        drop(Box::from_raw(disk_ptr));
    }
}
