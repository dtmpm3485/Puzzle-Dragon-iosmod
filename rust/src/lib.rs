#![no_std]

mod data;

use core::ffi::c_int;
use core::panic::PanicInfo;
use data::{ENC_BRANCH, ENC_MASK, ENC_OFFS, ENC_PATCH, ENC_SIG, SHARE_A};

#[panic_handler]
fn panic(_info: &PanicInfo) -> ! {
    loop {}
}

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
        // Index 6 is the subtraction replaced by a branch to the stub.
        let mut ok = words[i] & d.mask[i] == d.sig[i] & d.mask[i];
        if i == 6 && words[i] & 0x7c000000 == 0x14000000 {
            ok = true;
        }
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

/// Verify the one-hit site exists exactly once in [base, base+len).
/// Returns 1 when found. The patch itself is in the binary (runtime
/// code patching is blocked by code signing on stock iOS); this only
/// gates enabling the config byte the stub reads.
#[no_mangle]
pub extern "C" fn pad_core_verify(base: *const u8, len: usize, share_b: u32) -> c_int {
    if base.is_null() || len < 28 * 4 {
        return 0;
    }
    let d = decode(share_b);
    let words = unsafe { core::slice::from_raw_parts(base as *const u32, len / 4) };
    let mut count = 0;
    let mut i = 0;
    while i + 28 <= words.len() {
        if matches(&words[i..i + 28], &d) {
            count += 1;
            if count > 1 {
                return 0;
            }
        }
        i += 1;
    }
    if count == 1 {
        1
    } else {
        0
    }
}

