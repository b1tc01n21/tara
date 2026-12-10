// Each dedicated worker owns one instance. A fixed input/output area avoids
// exposing a general allocator to JavaScript. No secrets leave the browser.
use bitcoin::bip32::{ChildNumber, Xpub};
use bitcoin::secp256k1::Secp256k1;
use bitcoin::{Address, CompressedPublicKey, Network, NetworkKind};
use std::cell::RefCell;
use std::str::{from_utf8, FromStr};

thread_local! {
    static BUFFER: RefCell<[u8; 2048]> = const { RefCell::new([0; 2048]) };
}

#[no_mangle]
pub extern "C" fn buffer() -> *mut u8 {
    BUFFER.with(|buf| buf.borrow_mut().as_mut_ptr())
}

#[no_mangle]
pub extern "C" fn password_key(length: usize) -> bool {
    if !(1..=1024).contains(&length) {
        return false;
    }
    BUFFER.with(|buf| {
        let mut bytes = buf.borrow_mut();
        let (input, output) = bytes.split_at_mut(1056);
        pbkdf2::pbkdf2_hmac::<sha2::Sha256>(
            &input[..length],
            &input[1024..],
            600_000,
            &mut output[..32],
        );
        input.fill(0);
    });
    true
}

#[no_mangle]
pub extern "C" fn addresses(
    length: usize,
    kind: u32,
    branch: u32,
    start: u32,
    count: u32,
) -> usize {
    if length > 128
        || branch > 1
        || !(1..=20).contains(&count)
        || start >= (1 << 31)
        || start + count > (1 << 31)
    {
        return 0;
    }
    BUFFER.with(|buf| {
        let mut bytes = buf.borrow_mut();
        let text = from_utf8(&bytes[..length]).ok()?;
        let key = Xpub::from_str(text).ok()?;
        if key.network != NetworkKind::Main || key.depth != 3 || !key.child_number.is_hardened() {
            return None;
        }
        let secp = Secp256k1::verification_only();
        let parent = key
            .derive_pub(&secp, &[ChildNumber::from_normal_idx(branch).ok()?])
            .ok()?;
        let mut end = 0;
        for index in start..start + count {
            let child = parent
                .derive_pub(&secp, &[ChildNumber::from_normal_idx(index).ok()?])
                .ok()?
                .public_key;
            let public = CompressedPublicKey(child);
            let address = match kind {
                0 => Address::p2pkh(public, Network::Bitcoin),
                1 => Address::p2shwpkh(&public, Network::Bitcoin),
                2 => Address::p2wpkh(&public, Network::Bitcoin),
                3 => Address::p2tr(&secp, child.x_only_public_key().0, None, Network::Bitcoin),
                _ => return None,
            }
            .to_string();
            let next = end + address.len();
            bytes.get_mut(end..next)?.copy_from_slice(address.as_bytes());
            *bytes.get_mut(next)? = b'\n';
            end = next + 1;
        }
        Some(end)
    })
    .unwrap_or(0)
}
