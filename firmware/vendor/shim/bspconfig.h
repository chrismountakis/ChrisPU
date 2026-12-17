// Replacement for the bspconfig.h that the Vitis BSP generator writes. Here it only carries the xilffs (FatFs) options,
// which vendor/xilffs/ffconf.h reads as FILE_SYSTEM_* macros.
#ifndef BSPCONFIG_H
#define BSPCONFIG_H

#define FILE_SYSTEM_INTERFACE_SD
#define FILE_SYSTEM_READ_ONLY               // the firmware only reads the card
#define FILE_SYSTEM_USE_STRFUNC 1           // f_gets, for the manifest
#define FILE_SYSTEM_USE_LFN     1           // long file names, static buffer
#define FILE_SYSTEM_SET_FS_RPATH 0
#define FILE_SYSTEM_NUM_LOGIC_VOL 1

#endif
