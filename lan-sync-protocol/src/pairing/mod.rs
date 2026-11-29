//! Pairing passcode, SPAKE2 exchange, and state machine.

mod manager;
mod passcode;
mod state;

pub use manager::{
    ClientPairing, PairingApproveResult, PairingManager, ServerPairingSession,
};
pub use passcode::generate_passcode;
pub use state::PairingState;
