/*
 * thlntfs_ntfs.h — THLNTFS v2.0 C ABI bridging pure-Rust NTFS engine to Swift FSKit.
 *
 * Dual-licensed under Apache-2.0 OR MIT (compatible with Mac App Store).
 */

#ifndef THLNTFS_NTFS_H
#define THLNTFS_NTFS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define THLNTFS_ROOT_RECORD 5ULL
#define THLNTFS_NAME_MAX_BYTES 1024
#define THLNTFS_VOLUME_LABEL_BYTES 128

typedef struct thlntfs_volume thlntfs_volume_t;

typedef enum {
    THLNTFS_FT_UNKNOWN = 0,
    THLNTFS_FT_FILE = 1,
    THLNTFS_FT_DIR = 2,
    THLNTFS_FT_SYMLINK = 3
} thlntfs_file_type_t;

typedef int (*thlntfs_read_fn)(void *ctx, uint64_t offset, uint8_t *buf, size_t len);
typedef int (*thlntfs_write_fn)(void *ctx, uint64_t offset, const uint8_t *buf, size_t len);
typedef int (*thlntfs_flush_fn)(void *ctx);

typedef struct {
    thlntfs_read_fn  read;
    thlntfs_write_fn write;   /* NULL for read-only */
    thlntfs_flush_fn flush;   /* NULL if flush is a no-op */
    void            *ctx;
    uint64_t         size_bytes;
    uint32_t         block_size; /* Hint for cache block size (e.g. 4096) */
} thlntfs_blockdev_cfg_t;

typedef struct {
    char     volume_name[THLNTFS_VOLUME_LABEL_BYTES];
    uint64_t serial_number;
    uint64_t total_size;
    uint32_t cluster_size;
    uint32_t bytes_per_sector;
    uint16_t ntfs_version_major;
    uint16_t ntfs_version_minor;
    uint8_t  is_dirty;
    uint8_t  _pad[7];
} thlntfs_probe_info_t;

typedef struct {
    char     volume_name[THLNTFS_VOLUME_LABEL_BYTES];
    uint64_t total_size;
    uint64_t total_clusters;
    uint64_t free_clusters;
    uint64_t total_files;
    uint64_t free_files;
    uint32_t cluster_size;
    uint32_t bytes_per_sector;
    uint8_t  is_dirty;
    uint8_t  is_readonly;
    uint8_t  _pad[6];
} thlntfs_volume_stats_t;

typedef struct {
    uint64_t record_number;
    uint64_t size;
    uint64_t alloc_size;
    int64_t  atime_sec;
    int64_t  mtime_sec;
    int64_t  ctime_sec;
    int64_t  crtime_sec;
    uint32_t atime_nsec;
    uint32_t mtime_nsec;
    uint32_t ctime_nsec;
    uint32_t crtime_nsec;
    uint32_t file_attributes; /* NTFS FILE_ATTRIBUTE_* */
    uint16_t mode;
    uint16_t link_count;
    uint8_t  file_type; /* thlntfs_file_type_t */
    uint8_t  _pad[7];
} thlntfs_attr_t;

typedef struct {
    uint64_t record_number;
    uint8_t  file_type; /* thlntfs_file_type_t */
    uint8_t  _pad;
    uint16_t name_len;
    char     name[THLNTFS_NAME_MAX_BYTES];
} thlntfs_dirent_t;

/* Callback for readdir; return non-zero to continue, 0 to pause (packer full). */
typedef int (*thlntfs_dirent_cb)(void *ctx, const thlntfs_dirent_t *entry, uint64_t next_cookie);

/* Callback for batched readdir with inline attributes (attr may be NULL if include_attrs is false or stat unavailable). */
typedef int (*thlntfs_dirent_attr_cb)(void *ctx,
                                      const thlntfs_dirent_t *entry,
                                      const thlntfs_attr_t *attr,
                                      uint64_t next_cookie);

/* Thread-local diagnostics */
const char *thlntfs_last_error(void);
int thlntfs_last_errno(void);

/* Probe resource (lightweight validation + label + serial + dirty bit) */
int thlntfs_probe(const thlntfs_blockdev_cfg_t *cfg, thlntfs_probe_info_t *out_info);

/* Volume lifecycle */
thlntfs_volume_t *thlntfs_volume_mount(const thlntfs_blockdev_cfg_t *cfg,
                                       bool read_only,
                                       bool replay_log);
void thlntfs_volume_unmount(thlntfs_volume_t *vol);
int thlntfs_volume_sync(thlntfs_volume_t *vol);
bool thlntfs_volume_is_readonly(const thlntfs_volume_t *vol);
int thlntfs_volume_stats(thlntfs_volume_t *vol, thlntfs_volume_stats_t *out_stats);

/* Directory & inode lookup/stat */
int thlntfs_lookup_in_dir(thlntfs_volume_t *vol,
                          uint64_t dir_record,
                          const char *name,
                          thlntfs_dirent_t *out_entry,
                          thlntfs_attr_t *out_attr);

int thlntfs_stat_record(thlntfs_volume_t *vol,
                        uint64_t record_number,
                        thlntfs_attr_t *out_attr);

int thlntfs_readdir(thlntfs_volume_t *vol,
                    uint64_t dir_record,
                    uint64_t start_cookie,
                    thlntfs_dirent_cb cb,
                    void *cb_ctx);

int thlntfs_readdir_with_attrs(thlntfs_volume_t *vol,
                               uint64_t dir_record,
                               uint64_t start_cookie,
                               bool include_attrs,
                               thlntfs_dirent_attr_cb cb,
                               void *cb_ctx);

/* Data read & positional write */
int64_t thlntfs_read_record(thlntfs_volume_t *vol,
                            uint64_t record_number,
                            uint64_t offset,
                            uint8_t *buf,
                            uint64_t len);

int64_t thlntfs_pwrite_path(thlntfs_volume_t *vol,
                            const char *path,
                            uint64_t offset,
                            const uint8_t *buf,
                            uint64_t len);

int64_t thlntfs_pwrite_record(thlntfs_volume_t *vol,
                              uint64_t record_number,
                              const char *fallback_path,
                              uint64_t offset,
                              const uint8_t *buf,
                              uint64_t len);

/* Metadata mutations */
int64_t thlntfs_create_item(thlntfs_volume_t *vol,
                            const char *parent_path,
                            const char *name,
                            bool is_dir,
                            thlntfs_attr_t *out_attr);

int64_t thlntfs_create_symlink(thlntfs_volume_t *vol,
                               const char *parent_path,
                               const char *name,
                               const char *target,
                               thlntfs_attr_t *out_attr);

int64_t thlntfs_create_link(thlntfs_volume_t *vol,
                            uint64_t target_record,
                            const char *existing_path,
                            const char *new_parent_path,
                            const char *new_name,
                            thlntfs_attr_t *out_attr);

int thlntfs_remove_item(thlntfs_volume_t *vol, const char *path, bool is_dir);

int thlntfs_rename_item(thlntfs_volume_t *vol,
                        const char *old_path,
                        const char *new_basename,
                        bool replace_existing);

int thlntfs_move_item(thlntfs_volume_t *vol,
                      const char *old_path,
                      const char *new_parent_path,
                      const char *new_basename,
                      bool replace_existing);

int64_t thlntfs_truncate_path(thlntfs_volume_t *vol, const char *path, uint64_t new_size);

int64_t thlntfs_truncate_record(thlntfs_volume_t *vol,
                                uint64_t record_number,
                                const char *fallback_path,
                                uint64_t new_size);

int thlntfs_set_times_path(thlntfs_volume_t *vol,
                           const char *path,
                           const int64_t *atime_sec,
                           const int64_t *mtime_sec,
                           const int64_t *ctime_sec,
                           const int64_t *crtime_sec);

int thlntfs_set_times_record(thlntfs_volume_t *vol,
                             uint64_t record_number,
                             const char *fallback_path,
                             const int64_t *atime_sec,
                             const int64_t *mtime_sec,
                             const int64_t *ctime_sec,
                             const int64_t *crtime_sec);

int thlntfs_readlink_path(thlntfs_volume_t *vol,
                          const char *path,
                          char *out_buf,
                          size_t out_buf_len);

int thlntfs_readlink_record(thlntfs_volume_t *vol,
                            uint64_t record_number,
                            const char *fallback_path,
                            char *out_buf,
                            size_t out_buf_len);

/* Maintenance: check/repair & format */
int thlntfs_fsck(const thlntfs_blockdev_cfg_t *cfg,
                 bool clear_dirty,
                 uint8_t *out_dirty_cleared);

int thlntfs_mkfs(const thlntfs_blockdev_cfg_t *cfg,
                 uint32_t cluster_size,
                 const char *label);

int thlntfs_set_volume_label(thlntfs_volume_t *vol, const char *new_label);

#ifdef __cplusplus
}
#endif

#endif /* THLNTFS_NTFS_H */
