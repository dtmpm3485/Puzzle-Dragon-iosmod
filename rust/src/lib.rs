#![no_std]

mod data;

use core::ffi::{c_int, c_void};
use core::panic::PanicInfo;
use data::{ENC_BRANCH, ENC_MASK, ENC_OFFS, ENC_PATCH, ENC_SIG, SHARE_A};

#[panic_handler]
fn panic(_info: &PanicInfo) -> ! {
    loop {}
}

// mach_vm_protect / sys_icache_invalidate are provided by libSystem.
extern "C" {
    fn mach_task_self() -> u32;
    fn mach_vm_protect(task: u32, address: u64, size: u64, set_max: c_int, new_prot: c_int)
        -> c_int;
    fn sys_icache_invalidate(start: *mut c_void, size: usize);
}

const VM_PROT_READ: c_int = 0x1;
const VM_PROT_WRITE: c_int = 0x2;
const VM_PROT_EXECUTE: c_int = 0x4;
const VM_PROT_COPY: c_int = 0x10;

fn keystream(key: u32, i: u32) -> u32 {
    let mut x = key ^ 0x9e3779b9u32.wrapping_mul(i.wrapping_add(1));
    x ^= x >> 16;
    x = x.wrapping_mul(0x21f0aaad);
    x ^= x >> 15;
    x = x.wrapping_mul(0x735a2d97);
    x ^= x >> 15;
    x
}

struct Decoded {
    sig: [u32; 28],
    mask: [u32; 28],
    patch: [u32; 4],
    offs: [usize; 4],
    branch: [(usize, i32); 3],
}

fn decode(share_b: u32) -> Decoded {
    let key = core::hint::black_box(SHARE_A ^ share_b);
    let mut d = Decoded {
        sig: [0; 28],
        mask: [0; 28],
        patch: [0; 4],
        offs: [0; 4],
        branch: [(0, 0); 3],
    };
    let mut i = 0;
    while i < 28 {
        d.sig[i] = ENC_SIG[i] ^ keystream(key, i as u32);
        d.mask[i] = ENC_MASK[i] ^ keystream(key, 64 + i as u32);
        i += 1;
    }
    i = 0;
    while i < 4 {
        d.patch[i] = ENC_PATCH[i] ^ keystream(key, 128 + i as u32);
        d.offs[i] = (ENC_OFFS[i] ^ (keystream(key, 160 + i as u32) & 0xff) as u8) as usize;
        i += 1;
    }
    i = 0;
    while i < 3 {
        let v = ENC_BRANCH[i] ^ keystream(key, 192 + i as u32);
        d.branch[i] = ((v >> 16) as usize, (v & 0xffff) as i16 as i32);
        i += 1;
    }
    d
}

fn branch_offset(word: u32) -> i32 {
    if word & 0x7c000000 == 0x14000000 {
        let imm = (word & 0x03ffffff) as i32;
        let imm = if imm & 0x02000000 != 0 {
            imm - 0x04000000
        } else {
            imm
        };
        imm * 4
    } else {
        let imm = ((word >> 5) & 0x7ffff) as i32;
        let imm = if imm & 0x40000 != 0 {
            imm - 0x80000
        } else {
            imm
        };
        imm * 4
    }
}

fn matches(words: &[u32], d: &Decoded) -> bool {
    let mut i = 0;
    while i < 28 {
        // Patch points accept either the original or the patched word.
        let mut ok = words[i] & d.mask[i] == d.sig[i] & d.mask[i];
        if !ok {
            let mut j = 0;
            while j < 4 {
                if d.offs[j] == i * 4 && words[i] == d.patch[j] {
                    ok = true;
                }
                j += 1;
            }
        }
        if !ok {
            return false;
        }
        i += 1;
    }
    let mut i = 0;
    while i < 3 {
        let (idx, want) = d.branch[i];
        // A patched branch point no longer carries the original branch.
        let mut is_patch_point = false;
        let mut j = 0;
        while j < 4 {
            if d.offs[j] == idx * 4 {
                is_patch_point = true;
            }
            j += 1;
        }
        if !is_patch_point && branch_offset(words[idx]) != want {
            return false;
        }
        i += 1;
    }
    true
}

static mut SITE: usize = 0;
static mut ORIGINAL: [u32; 4] = [0; 4];
static mut APPLIED: bool = false;

unsafe fn write_words(site: usize, offs: &[usize; 4], words: *const u32) -> bool {
    let page = (site as u64) & !0x3fffu64;
    let task = mach_task_self();
    if mach_vm_protect(
        task,
        page,
        0x4000,
        0,
        VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY,
    ) != 0
    {
        return false;
    }
    let mut i = 0;
    while i < 4 {
        core::ptr::write_volatile((site + offs[i]) as *mut u32, *words.add(i));
        i += 1;
    }
    sys_icache_invalidate(site as *mut c_void, 0x40);
    mach_vm_protect(task, page, 0x4000, 0, VM_PROT_READ | VM_PROT_EXECUTE) == 0
}

/// Find the site in [base, base+len) and apply (enable=1) or restore (0).
/// Returns 1 when the requested state is active, 0 on failure.
/// The site must match exactly once; otherwise nothing is written.
#[no_mangle]
pub extern "C" fn pad_core_set_onehit(
    base: *const u8,
    len: usize,
    share_b: u32,
    enable: c_int,
) -> c_int {
    if base.is_null() || len < 28 * 4 {
        return 0;
    }
    let d = decode(share_b);
    unsafe {
        if SITE == 0 {
            let words = core::slice::from_raw_parts(base as *const u32, len / 4);
            let mut found = 0usize;
            let mut count = 0;
            let mut i = 0;
            while i + 28 <= words.len() {
                if matches(&words[i..i + 28], &d) {
                    found = base as usize + i * 4;
                    count += 1;
                    if count > 1 {
                        break;
                    }
                }
                i += 1;
            }
            if count != 1 {
                return 0;
            }
            SITE = found;
            let mut j = 0;
            while j < 4 {
                ORIGINAL[j] = core::ptr::read_volatile((SITE + d.offs[j]) as *const u32);
                // If the binary was already patched, originals are the
                // signature words, so toggling off still restores them.
                if ORIGINAL[j] == d.patch[j] {
                    ORIGINAL[j] = d.sig[d.offs[j] / 4];
                }
                j += 1;
            }
            APPLIED = core::ptr::read_volatile((SITE + d.offs[0]) as *const u32) == d.patch[0];
        }
        if enable != 0 {
            if APPLIED || write_words(SITE, &d.offs, d.patch.as_ptr()) {
                APPLIED = true;
                return 1;
            }
            0
        } else if !APPLIED {
            1
        } else if write_words(SITE, &d.offs, &raw const ORIGINAL as *const u32) {
            APPLIED = false;
            1
        } else {
            0
        }
    }
}

#[no_mangle]
pub extern "C" fn pad_core_is_applied() -> c_int {
    unsafe { if APPLIED { 1 } else { 0 } }
}
