// Reads the SD card: mounts it, parses boot.cfg, loads the bitstream and the images of an entry into DDR.
// File access is FatFs (vendor/xilffs) on top of the Xilinx SD driver. The manifest format is described in sdcard/README.txt.
#ifndef LOADER_H
#define LOADER_H
#include <stdint.h>

// error codes, 0 is success. They also go to the menu through launch_t.err
enum { LERR_NONE = 0, LERR_MOUNT = 1, LERR_MANIFEST = 2, LERR_OPEN = 3, LERR_READ = 4, LERR_RANGE = 5, LERR_NOENTRY = 6,
       LERR_BITSTREAM = 7 };

#define BIT_STAGE   0x01000000u          // where the bitstream is staged in DDR (the ARM's half), same as the Mac loader

int  loader_mount(void);                                   // mounts the card, LERR_MOUNT if there is none or it cannot be read
int  loader_manifest(const char *path);                    // parses the manifest, LERR_MANIFEST on a syntax error
int  loader_entry_count(void);
const char *loader_entry_name(int i);
void loader_entry_video(int i, uint32_t *width, uint32_t *height);   // the entry's frame size, 320x200 unless its section says video = WxH

// reads a whole file to addr; addr and size must lie inside [lo, hi). Returns a LERR_* code, the size in *size
int  loader_load_file(const char *path, uint32_t addr, uint32_t lo, uint32_t hi, uint32_t *size);
uint32_t loader_last_size(void);                           // size of the file loaded last (for the selftest)
int  loader_load_bitstream(uint32_t *size);                // the manifest's bitstream into BIT_STAGE
int  loader_load_menu(void);                               // the manifest's menu image into the core's memory
int  loader_load_entry(int i);                             // all images of entry i into the core's memory

void loader_publish_table(void);                           // writes the entry names to the launch block, magic last

#endif
