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

#[test]
fn test_symlink_create_and_normalized_readlink() {
    let disk_size = 16 * 1024 * 1024usize;
    let disk_ptr = Box::into_raw(Box::new(MemDisk::new(disk_size)));
    let cfg = ThlntfsBlockdevCfg {
        read: Some(mem_read),
        write: Some(mem_write),
        flush: Some(mem_flush),
        ctx: disk_ptr as *mut c_void,
        size_bytes: disk_size as u64,
        block_size: 4096,
    };

    let label = CString::new("SYMLINK").unwrap();
    assert_eq!(thlntfs_mkfs(&cfg, 4096, label.as_ptr()), 0);
    let vol = thlntfs_volume_mount(&cfg, false, false);
    assert!(!vol.is_null());

    let root = CString::new("/").unwrap();
    let sym_rel_name = CString::new("rel_link").unwrap();
    let sym_rel_target = CString::new("sub/nested/file.txt").unwrap();
    let mut rel_attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    let rel_rec = thlntfs_create_symlink(
        vol,
        root.as_ptr(),
        sym_rel_name.as_ptr(),
        sym_rel_target.as_ptr(),
        rel_attr.as_mut_ptr(),
    );
    assert!(rel_rec > 5, "symlink create failed: {:?}", unsafe {
        CStr::from_ptr(thlntfs_last_error())
    });
    let rel_attr = unsafe { rel_attr.assume_init() };
    assert_eq!(rel_attr.file_type, THLNTFS_FT_SYMLINK);

    let sym_abs_name = CString::new("abs_link").unwrap();
    let sym_abs_target = CString::new("/dir/hello.bin").unwrap();
    let mut abs_attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    let abs_rec = thlntfs_create_symlink(
        vol,
        root.as_ptr(),
        sym_abs_name.as_ptr(),
        sym_abs_target.as_ptr(),
        abs_attr.as_mut_ptr(),
    );
    assert!(abs_rec > 5);

    // 确认无论是按路径还是按记录号 readlink，反斜杠均已规范化为 '/'
    let mut buf = [0 as std::ffi::c_char; 512];
    let rel_path = CString::new("/rel_link").unwrap();
    let n1 = thlntfs_readlink_path(vol, rel_path.as_ptr(), buf.as_mut_ptr(), buf.len());
    assert!(n1 > 0);
    assert_eq!(
        unsafe { CStr::from_ptr(buf.as_ptr()) }.to_str().unwrap(),
        "sub/nested/file.txt"
    );

    buf.fill(0);
    let n2 = thlntfs_readlink_record(
        vol,
        abs_rec as u64,
        std::ptr::null(),
        buf.as_mut_ptr(),
        buf.len(),
    );
    assert!(n2 > 0);
    assert_eq!(
        unsafe { CStr::from_ptr(buf.as_ptr()) }.to_str().unwrap(),
        "/dir/hello.bin"
    );

    assert_eq!(thlntfs_volume_sync(vol), 0);
    thlntfs_volume_unmount(vol);

    let mut dirty = 0u8;
    assert_eq!(thlntfs_fsck(&cfg, false, &mut dirty), 0);
    unsafe { drop(Box::from_raw(disk_ptr)); }
}

#[test]
fn test_hardlink_cross_dir_record_io_and_partial_unlink() {
    let disk_size = 16 * 1024 * 1024usize;
    let disk_ptr = Box::into_raw(Box::new(MemDisk::new(disk_size)));
    let cfg = ThlntfsBlockdevCfg {
        read: Some(mem_read),
        write: Some(mem_write),
        flush: Some(mem_flush),
        ctx: disk_ptr as *mut c_void,
        size_bytes: disk_size as u64,
        block_size: 4096,
    };

    let label = CString::new("HARDLINK").unwrap();
    assert_eq!(thlntfs_mkfs(&cfg, 4096, label.as_ptr()), 0);
    let vol = thlntfs_volume_mount(&cfg, false, false);
    assert!(!vol.is_null());

    let root = CString::new("/").unwrap();
    let sub_name = CString::new("sub").unwrap();
    let sub_path = CString::new("/sub").unwrap();
    let mut sub_attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    assert!(thlntfs_create_item(vol, root.as_ptr(), sub_name.as_ptr(), true, sub_attr.as_mut_ptr()) > 5);

    // 创建原文件 /a.bin
    let a_name = CString::new("a.bin").unwrap();
    let a_path = CString::new("/a.bin").unwrap();
    let mut a_attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    let a_rec = thlntfs_create_item(vol, root.as_ptr(), a_name.as_ptr(), false, a_attr.as_mut_ptr());
    assert!(a_rec > 5);
    let payload1 = vec![0x42u8; 8192];
    assert_eq!(
        thlntfs_pwrite_path(vol, a_path.as_ptr(), 0, payload1.as_ptr(), payload1.len() as u64),
        payload1.len() as i64
    );

    // 对目录硬链接应拒绝（EPERM）
    let bad_dir_link = CString::new("bad_dir").unwrap();
    assert_eq!(
        thlntfs_create_link(
            vol,
            unsafe { sub_attr.assume_init() }.record_number,
            sub_path.as_ptr(),
            root.as_ptr(),
            bad_dir_link.as_ptr(),
            std::ptr::null_mut()
        ),
        -1
    );
    assert_eq!(thlntfs_last_errno(), libc::EPERM);

    // 创建硬链接 /sub/b.bin -> inode a_rec
    let b_name = CString::new("b.bin").unwrap();
    let mut b_attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    let linked_rec = thlntfs_create_link(
        vol,
        a_rec as u64,
        a_path.as_ptr(),
        sub_path.as_ptr(),
        b_name.as_ptr(),
        b_attr.as_mut_ptr(),
    );
    assert_eq!(linked_rec, a_rec);
    assert_eq!(unsafe { b_attr.assume_init() }.link_count, 2);

    // 删掉第一个链接 /a.bin
    assert_eq!(thlntfs_remove_item(vol, a_path.as_ptr(), false), 0);
    let mut stat_after = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    assert_eq!(thlntfs_stat_record(vol, a_rec as u64, stat_after.as_mut_ptr()), 0);
    let stat_after = unsafe { stat_after.assume_init() };
    assert_eq!(stat_after.link_count, 1);
    assert_eq!(stat_after.size, 8192);

    // 使用已经失效的 fallback_path = "/a.bin" 通过 record API 追加写入与建第三个链接，应能通过 MFT 回溯自动定位到 /sub/b.bin
    let payload2 = vec![0x77u8; 4096];
    assert_eq!(
        thlntfs_pwrite_record(
            vol,
            a_rec as u64,
            a_path.as_ptr(),
            8192,
            payload2.as_ptr(),
            payload2.len() as u64
        ),
        payload2.len() as i64
    );
    let c_name = CString::new("c.bin").unwrap();
    let mut c_attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    assert_eq!(
        thlntfs_create_link(
            vol,
            a_rec as u64,
            a_path.as_ptr(),
            root.as_ptr(),
            c_name.as_ptr(),
            c_attr.as_mut_ptr()
        ),
        a_rec
    );
    assert_eq!(unsafe { c_attr.assume_init() }.link_count, 2);

    // 验证数据与长度一致
    let mut verify = vec![0u8; 12288];
    assert_eq!(
        thlntfs_read_record(vol, a_rec as u64, 0, verify.as_mut_ptr(), 12288),
        12288
    );
    assert!(verify[..8192].iter().all(|&b| b == 0x42));
    assert!(verify[8192..].iter().all(|&b| b == 0x77));

    assert_eq!(thlntfs_volume_sync(vol), 0);
    thlntfs_volume_unmount(vol);

    let mut dirty = 0u8;
    assert_eq!(thlntfs_fsck(&cfg, false, &mut dirty), 0);
    unsafe { drop(Box::from_raw(disk_ptr)); }
}

#[test]
fn test_cross_directory_move_and_overwrite_semantics() {
    let disk_size = 16 * 1024 * 1024usize;
    let disk_ptr = Box::into_raw(Box::new(MemDisk::new(disk_size)));
    let cfg = ThlntfsBlockdevCfg {
        read: Some(mem_read),
        write: Some(mem_write),
        flush: Some(mem_flush),
        ctx: disk_ptr as *mut c_void,
        size_bytes: disk_size as u64,
        block_size: 4096,
    };

    let label = CString::new("MOVE").unwrap();
    assert_eq!(thlntfs_mkfs(&cfg, 4096, label.as_ptr()), 0);
    let vol = thlntfs_volume_mount(&cfg, false, false);
    assert!(!vol.is_null());

    let root = CString::new("/").unwrap();
    let d1 = CString::new("d1").unwrap();
    let d2 = CString::new("d2").unwrap();
    assert!(thlntfs_create_item(vol, root.as_ptr(), d1.as_ptr(), true, std::ptr::null_mut()) > 5);
    assert!(thlntfs_create_item(vol, root.as_ptr(), d2.as_ptr(), true, std::ptr::null_mut()) > 5);

    let d1_path = CString::new("/d1").unwrap();
    let d2_path = CString::new("/d2").unwrap();
    let src_name = CString::new("src.txt").unwrap();
    let src_path = CString::new("/d1/src.txt").unwrap();
    let mut src_attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    let src_rec = thlntfs_create_item(vol, d1_path.as_ptr(), src_name.as_ptr(), false, src_attr.as_mut_ptr());
    assert!(src_rec > 5);
    let data = b"cross-dir-move-payload";
    assert_eq!(
        thlntfs_pwrite_path(vol, src_path.as_ptr(), 0, data.as_ptr(), data.len() as u64),
        data.len() as i64
    );

    // 跨目录移动且无冲突 -> 保持相同 recordNumber（零拷贝移动）
    let moved_name = CString::new("moved.txt").unwrap();
    assert_eq!(
        thlntfs_move_item(vol, src_path.as_ptr(), d2_path.as_ptr(), moved_name.as_ptr(), false),
        0,
        "move failed: {:?}",
        unsafe { CStr::from_ptr(thlntfs_last_error()) }
    );
    let d2_rec = unsafe {
        let mut entry = std::mem::MaybeUninit::<ThlntfsDirent>::zeroed();
        let mut attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
        let mut d2_e = std::mem::MaybeUninit::<ThlntfsDirent>::zeroed();
        let mut d2_a = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
        assert_eq!(thlntfs_lookup_in_dir(vol, THLNTFS_ROOT_RECORD, d2.as_ptr(), d2_e.as_mut_ptr(), d2_a.as_mut_ptr()), 0);
        assert_eq!(
            thlntfs_lookup_in_dir(vol, d2_a.assume_init().record_number, moved_name.as_ptr(), entry.as_mut_ptr(), attr.as_mut_ptr()),
            0
        );
        attr.assume_init().record_number
    };
    assert_eq!(d2_rec, src_rec as u64);

    // 非覆盖移动遇到冲突 -> EEXIST
    let blocker_name = CString::new("blocker.txt").unwrap();
    assert!(thlntfs_create_item(vol, d1_path.as_ptr(), blocker_name.as_ptr(), false, std::ptr::null_mut()) > 5);
    let moved_path = CString::new("/d2/moved.txt").unwrap();
    assert_eq!(
        thlntfs_move_item(vol, moved_path.as_ptr(), d1_path.as_ptr(), blocker_name.as_ptr(), false),
        -1
    );
    assert_eq!(thlntfs_last_errno(), libc::EEXIST);

    // 允许覆盖时替换成功且原内容 intact
    assert_eq!(
        thlntfs_move_item(vol, moved_path.as_ptr(), d1_path.as_ptr(), blocker_name.as_ptr(), true),
        0
    );
    let mut read_buf = vec![0u8; data.len()];
    assert_eq!(
        thlntfs_read_record(vol, src_rec as u64, 0, read_buf.as_mut_ptr(), data.len() as u64),
        data.len() as i64
    );
    assert_eq!(&read_buf[..], &data[..]);

    // 目录跨父级原生递归移动 + 防止移入自身子目录 (EINVAL)
    let sub_d2 = CString::new("/d2/sub").unwrap();
    let sub_name = CString::new("sub").unwrap();
    let leaf_name = CString::new("leaf.bin").unwrap();
    assert!(thlntfs_create_item(vol, d2_path.as_ptr(), sub_name.as_ptr(), true, std::ptr::null_mut()) > 5);
    let leaf_rec = thlntfs_create_item(vol, sub_d2.as_ptr(), leaf_name.as_ptr(), false, std::ptr::null_mut());
    assert!(leaf_rec > 5);

    // 不允许把 /d2 移动到自身的子目录 /d2/sub 中
    let d2_in_sub = CString::new("self_loop").unwrap();
    assert_eq!(
        thlntfs_move_item(vol, d2_path.as_ptr(), sub_d2.as_ptr(), d2_in_sub.as_ptr(), false),
        -1
    );
    assert_eq!(thlntfs_last_errno(), libc::EINVAL);

    // 正常跨目录移动非空目录 /d2 -> /d1/d2_moved，应保留子目录与文件 record
    let d2_moved_name = CString::new("d2_moved").unwrap();
    assert_eq!(
        thlntfs_move_item(vol, d2_path.as_ptr(), d1_path.as_ptr(), d2_moved_name.as_ptr(), false),
        0,
        "dir move failed: {:?}",
        unsafe { CStr::from_ptr(thlntfs_last_error()) }
    );
    let moved_leaf_rec = unsafe {
        let mut e1 = std::mem::MaybeUninit::<ThlntfsDirent>::zeroed();
        let mut a1 = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
        let mut d1_e = std::mem::MaybeUninit::<ThlntfsDirent>::zeroed();
        let mut d1_a = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
        assert_eq!(thlntfs_lookup_in_dir(vol, THLNTFS_ROOT_RECORD, d1.as_ptr(), d1_e.as_mut_ptr(), d1_a.as_mut_ptr()), 0);
        assert_eq!(thlntfs_lookup_in_dir(vol, d1_a.assume_init().record_number, d2_moved_name.as_ptr(), e1.as_mut_ptr(), a1.as_mut_ptr()), 0);
        let mut e2 = std::mem::MaybeUninit::<ThlntfsDirent>::zeroed();
        let mut a2 = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
        assert_eq!(thlntfs_lookup_in_dir(vol, a1.assume_init().record_number, sub_name.as_ptr(), e2.as_mut_ptr(), a2.as_mut_ptr()), 0);
        let mut e3 = std::mem::MaybeUninit::<ThlntfsDirent>::zeroed();
        let mut a3 = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
        assert_eq!(thlntfs_lookup_in_dir(vol, a2.assume_init().record_number, leaf_name.as_ptr(), e3.as_mut_ptr(), a3.as_mut_ptr()), 0);
        a3.assume_init().record_number
    };
    assert_eq!(moved_leaf_rec, leaf_rec as u64);

    thlntfs_volume_unmount(vol);
    let mut dirty = 0u8;
    assert_eq!(thlntfs_fsck(&cfg, false, &mut dirty), 0);
    unsafe { drop(Box::from_raw(disk_ptr)); }
}

#[test]
fn test_large_directory_3000_entries_btree_split_and_cookie_pagination() {
    use std::collections::HashSet;

    let disk_size = 32 * 1024 * 1024usize;
    let disk_ptr = Box::into_raw(Box::new(MemDisk::new(disk_size)));
    let cfg = ThlntfsBlockdevCfg {
        read: Some(mem_read),
        write: Some(mem_write),
        flush: Some(mem_flush),
        ctx: disk_ptr as *mut c_void,
        size_bytes: disk_size as u64,
        block_size: 4096,
    };

    let label = CString::new("BTREE3K").unwrap();
    assert_eq!(thlntfs_mkfs(&cfg, 4096, label.as_ptr()), 0);
    let vol = thlntfs_volume_mount(&cfg, false, false);
    assert!(!vol.is_null());

    let root = CString::new("/").unwrap();
    let dir_name = CString::new("huge").unwrap();
    let dir_path = CString::new("/huge").unwrap();
    let mut dir_attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    let dir_rec = thlntfs_create_item(vol, root.as_ptr(), dir_name.as_ptr(), true, dir_attr.as_mut_ptr());
    assert!(dir_rec > 5);

    const TOTAL: usize = 3000;
    for i in 0..TOTAL {
        let name = CString::new(format!("file_{i:04}.dat")).unwrap();
        let rc = thlntfs_create_item(vol, dir_path.as_ptr(), name.as_ptr(), false, std::ptr::null_mut());
        assert!(rc > 5, "failed at file {i}: {:?}", unsafe { CStr::from_ptr(thlntfs_last_error()) });
    }

    // 模拟 FSKit 分页每次最多打包 127 个条目并利用 next_cookie 续扫
    struct PageCtx {
        names: Vec<String>,
        next_cookie: u64,
        limit: usize,
        count: usize,
    }
    unsafe extern "C" fn collect_page(
        ctx: *mut c_void,
        entry: *const ThlntfsDirent,
        next_cookie: u64,
    ) -> std::ffi::c_int {
        let p = unsafe { &mut *(ctx as *mut PageCtx) };
        let name = unsafe { CStr::from_ptr((*entry).name.as_ptr()) }
            .to_str()
            .unwrap()
            .to_string();
        p.names.push(name);
        p.next_cookie = next_cookie;
        p.count += 1;
        if p.count >= p.limit { 0 } else { 1 }
    }

    let mut seen = HashSet::with_capacity(TOTAL);
    let mut cookie = 0u64;
    loop {
        let mut page = PageCtx {
            names: Vec::new(),
            next_cookie: cookie,
            limit: 127,
            count: 0,
        };
        let rc = thlntfs_readdir(
            vol,
            dir_rec as u64,
            cookie,
            Some(collect_page),
            &mut page as *mut PageCtx as *mut c_void,
        );
        assert_eq!(rc, 0);
        if page.names.is_empty() {
            break;
        }
        for name in page.names {
            assert!(seen.insert(name.clone()), "duplicate entry returned by pagination: {name}");
        }
        cookie = page.next_cookie;
    }
    assert_eq!(seen.len(), TOTAL);
    assert!(seen.contains("file_0000.dat"));
    assert!(seen.contains("file_2999.dat"));

    thlntfs_volume_unmount(vol);
    let mut dirty = 0u8;
    assert_eq!(thlntfs_fsck(&cfg, false, &mut dirty), 0);
    unsafe { drop(Box::from_raw(disk_ptr)); }
}

#[test]
fn test_fragmented_writes_enospc_boundary_and_space_reclaim() {
    // 使用较小的 12 MiB 卷制造碎片并测试 ENOSPC 满盘与删除后回收能力
    let disk_size = 12 * 1024 * 1024usize;
    let disk_ptr = Box::into_raw(Box::new(MemDisk::new(disk_size)));
    let cfg = ThlntfsBlockdevCfg {
        read: Some(mem_read),
        write: Some(mem_write),
        flush: Some(mem_flush),
        ctx: disk_ptr as *mut c_void,
        size_bytes: disk_size as u64,
        block_size: 4096,
    };

    let label = CString::new("FRAGFULL").unwrap();
    assert_eq!(thlntfs_mkfs(&cfg, 4096, label.as_ptr()), 0);
    let vol = thlntfs_volume_mount(&cfg, false, false);
    assert!(!vol.is_null());

    let root = CString::new("/").unwrap();
    let chunk64k = vec![0xABu8; 64 * 1024];
    let mut kept = Vec::new();

    // 写入小块直到快满，触发分散簇布局后删除奇数块制造棋盘式空洞
    for i in 0..80 {
        let fname = CString::new(format!("s_{i:02}.bin")).unwrap();
        let fpath = CString::new(format!("/s_{i:02}.bin")).unwrap();
        let rec = thlntfs_create_item(vol, root.as_ptr(), fname.as_ptr(), false, std::ptr::null_mut());
        if rec < 0 {
            break;
        }
        let w = thlntfs_pwrite_path(vol, fpath.as_ptr(), 0, chunk64k.as_ptr(), chunk64k.len() as u64);
        if w < 0 {
            let _ = thlntfs_remove_item(vol, fpath.as_ptr(), false);
            break;
        }
        kept.push(fpath);
    }
    assert!(kept.len() >= 20);
    for (idx, p) in kept.iter().enumerate() {
        if idx % 2 == 1 {
            assert_eq!(thlntfs_remove_item(vol, p.as_ptr(), false), 0);
        }
    }

    // 在高碎片空洞盘上写入跨多个非连续 run 的大文件，触发 mapping_pairs 自动重试扩展
    let frag_name = CString::new("frag_big.bin").unwrap();
    let frag_path = CString::new("/frag_big.bin").unwrap();
    let mut frag_attr = std::mem::MaybeUninit::<ThlntfsAttr>::zeroed();
    let frag_rec = thlntfs_create_item(vol, root.as_ptr(), frag_name.as_ptr(), false, frag_attr.as_mut_ptr());
    assert!(frag_rec > 5);

    let block4k = vec![0xCDu8; 4096];
    let mut off = 0u64;
    let mut hit_enospc = false;
    for _ in 0..2000 {
        let w = thlntfs_pwrite_record(vol, frag_rec as u64, frag_path.as_ptr(), off, block4k.as_ptr(), 4096);
        if w < 0 {
            assert_eq!(thlntfs_last_errno(), libc::ENOSPC);
            hit_enospc = true;
            break;
        }
        off += 4096;
    }
    assert!(hit_enospc, "expected ENOSPC when exhausting volume");
    assert!(off >= 512 * 1024, "expected substantial fragmented write before ENOSPC, got {off}");

    // 删除一半保留的小块，验证空间立刻回收，可继续写入新文件
    for (idx, p) in kept.iter().enumerate() {
        if idx % 2 == 0 {
            assert_eq!(thlntfs_remove_item(vol, p.as_ptr(), false), 0);
        }
    }
    let after_name = CString::new("recovered.bin").unwrap();
    let after_path = CString::new("/recovered.bin").unwrap();
    assert!(thlntfs_create_item(vol, root.as_ptr(), after_name.as_ptr(), false, std::ptr::null_mut()) > 5);
    assert_eq!(
        thlntfs_pwrite_path(vol, after_path.as_ptr(), 0, chunk64k.as_ptr(), chunk64k.len() as u64),
        chunk64k.len() as i64
    );

    thlntfs_volume_unmount(vol);
    let mut dirty = 0u8;
    assert_eq!(thlntfs_fsck(&cfg, false, &mut dirty), 0);
    unsafe { drop(Box::from_raw(disk_ptr)); }
}


#[test]
fn test_readdir_with_attrs_batched_and_symlink_classification() {
    use std::collections::HashMap;

    let disk_size = 16 * 1024 * 1024usize;
    let disk_ptr = Box::into_raw(Box::new(MemDisk::new(disk_size)));
    let cfg = ThlntfsBlockdevCfg {
        read: Some(mem_read),
        write: Some(mem_write),
        flush: Some(mem_flush),
        ctx: disk_ptr as *mut c_void,
        size_bytes: disk_size as u64,
        block_size: 4096,
    };

    let label = CString::new("BATCHED").unwrap();
    assert_eq!(thlntfs_mkfs(&cfg, 4096, label.as_ptr()), 0);
    let vol = thlntfs_volume_mount(&cfg, false, false);
    assert!(!vol.is_null());

    let root = CString::new("/").unwrap();
    let dir_name = CString::new("sub").unwrap();
    assert!(thlntfs_create_item(vol, root.as_ptr(), dir_name.as_ptr(), true, std::ptr::null_mut()) > 5);

    let sym_name = CString::new("link").unwrap();
    let sym_target = CString::new("item_001.bin").unwrap();
    assert!(thlntfs_create_symlink(vol, root.as_ptr(), sym_name.as_ptr(), sym_target.as_ptr(), std::ptr::null_mut()) > 5);

    for i in 0..160 {
        let fname = CString::new(format!("item_{i:03}.bin")).unwrap();
        let rc = thlntfs_create_item(vol, root.as_ptr(), fname.as_ptr(), false, std::ptr::null_mut());
        assert!(rc > 5);
    }
    let payload = b"batched-stat-size";
    let f0 = CString::new("/item_000.bin").unwrap();
    assert_eq!(
        thlntfs_pwrite_path(vol, f0.as_ptr(), 0, payload.as_ptr(), payload.len() as u64),
        payload.len() as i64
    );

    struct BatchCtx {
        entries: Vec<(String, u8, u64)>,
        next_cookie: u64,
        limit: usize,
    }
    unsafe extern "C" fn collect_attr_cb(
        ctx: *mut c_void,
        entry: *const ThlntfsDirent,
        attr: *const ThlntfsAttr,
        next_cookie: u64,
    ) -> std::ffi::c_int {
        let state = unsafe { &mut *(ctx as *mut BatchCtx) };
        let name = unsafe { CStr::from_ptr((*entry).name.as_ptr()) }
            .to_str()
            .unwrap()
            .to_string();
        assert!(!attr.is_null(), "expected inline attr for {name}");
        let size = unsafe { (*attr).size };
        assert_eq!(unsafe { (*entry).file_type }, unsafe { (*attr).file_type });
        state.entries.push((name, unsafe { (*entry).file_type }, size));
        state.next_cookie = next_cookie;
        if state.entries.len() >= state.limit { 0 } else { 1 }
    }

    let mut all: HashMap<String, (u8, u64)> = HashMap::new();
    let mut cookie = 0u64;
    loop {
        let mut ctx = BatchCtx {
            entries: Vec::new(),
            next_cookie: cookie,
            limit: 64,
        };
        let rc = thlntfs_readdir_with_attrs(
            vol,
            THLNTFS_ROOT_RECORD,
            cookie,
            true,
            Some(collect_attr_cb),
            &mut ctx as *mut BatchCtx as *mut c_void,
        );
        assert_eq!(rc, 0);
        if ctx.entries.is_empty() {
            break;
        }
        for (name, ftype, size) in ctx.entries {
            assert!(all.insert(name.clone(), (ftype, size)).is_none(), "duplicate {name}");
        }
        cookie = ctx.next_cookie;
    }

    assert_eq!(all.len(), 162);
    assert_eq!(all.get("sub").map(|v| v.0), Some(THLNTFS_FT_DIR));
    assert_eq!(all.get("link").map(|v| v.0), Some(THLNTFS_FT_SYMLINK));
    assert_eq!(all.get("item_000.bin"), Some(&(THLNTFS_FT_FILE, payload.len() as u64)));

    thlntfs_volume_unmount(vol);
    unsafe { drop(Box::from_raw(disk_ptr)); }
}
