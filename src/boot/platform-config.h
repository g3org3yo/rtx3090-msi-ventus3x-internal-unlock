/* Local internal-partition configuration (Hermes-built internal package).
 * Internal partition = Disk 0 partition 3, label GPUUNLOCK, drive U:
 * Windows ESP        = Disk 2 partition 1 (NVMe, shared CachyOS/Windows ESP).
 * Generated header; excluded from the local-profile input digest. */
#define GU_INTERNAL_PARTITION_INITIALIZER {0x4b37dd9d,0xecf1,0x4f7e,{0x8f,0xfa,0x67,0x23,0xb3,0xf8,0xa1,0x82}}
#define GU_WINDOWS_PARTITION_INITIALIZER {0x9d2bdab9,0x2e3b,0x4a6a,{0xbb,0xc7,0x33,0x31,0x27,0x19,0xba,0xda}}
