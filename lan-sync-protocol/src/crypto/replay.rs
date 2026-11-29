//! Sliding replay window (§5.4).

use crate::constants::REPLAY_WINDOW_SIZE;
use crate::error::{Error, ErrorCode, Result};

/// 1024-bit sliding window for directional sequence numbers.
#[derive(Debug, Clone)]
pub struct ReplayWindow {
    /// Highest accepted sequence (0 means none yet).
    highest: u64,
    /// 1024-bit bitmap: distance `d` from `highest` is bit `d`.
    bitmap: [u64; 16],
}

impl Default for ReplayWindow {
    fn default() -> Self {
        Self::new()
    }
}

impl ReplayWindow {
    /// Create an empty window.
    pub fn new() -> Self {
        Self {
            highest: 0,
            bitmap: [0; 16],
        }
    }

    /// Highest accepted sequence, or 0 if empty.
    pub fn highest(&self) -> u64 {
        self.highest
    }

    fn is_marked(&self, distance: usize) -> bool {
        let word = distance / 64;
        let bit = distance % 64;
        (self.bitmap[word] & (1u64 << bit)) != 0
    }

    fn mark(&mut self, distance: usize) {
        let word = distance / 64;
        let bit = distance % 64;
        self.bitmap[word] |= 1u64 << bit;
    }

    fn shift_up(&mut self, new_highest: u64) {
        let shift = new_highest - self.highest;
        if shift >= REPLAY_WINDOW_SIZE {
            self.bitmap = [0; 16];
        } else {
            let shift = shift as usize;
            // Shift bitmap toward higher distances (older messages).
            let mut new_bitmap = [0u64; 16];
            for distance in 0..(REPLAY_WINDOW_SIZE as usize) {
                if self.is_marked(distance) {
                    let new_distance = distance + shift;
                    if new_distance < REPLAY_WINDOW_SIZE as usize {
                        let word = new_distance / 64;
                        let bit = new_distance % 64;
                        new_bitmap[word] |= 1u64 << bit;
                    }
                }
            }
            self.bitmap = new_bitmap;
        }
        self.highest = new_highest;
        // Mark the new highest (distance 0).
        self.mark(0);
    }

    /// Accept `seq` if it is new and within the window; mark it received.
    pub fn accept(&mut self, seq: u64) -> Result<()> {
        if seq == 0 {
            return Err(Error::protocol(
                ErrorCode::BadRequest,
                "seq must be >= 1",
            ));
        }

        if self.highest == 0 {
            self.highest = seq;
            self.bitmap = [0; 16];
            self.mark(0);
            return Ok(());
        }

        if seq > self.highest {
            self.shift_up(seq);
            return Ok(());
        }

        let distance = self.highest - seq;
        if distance >= REPLAY_WINDOW_SIZE {
            return Err(Error::protocol(
                ErrorCode::ReplayDetected,
                "sequence outside replay window",
            ));
        }

        let idx = distance as usize;
        if self.is_marked(idx) {
            return Err(Error::protocol(
                ErrorCode::ReplayDetected,
                "duplicate sequence",
            ));
        }
        self.mark(idx);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_in_order_and_rejects_replay() {
        let mut w = ReplayWindow::new();
        w.accept(1).unwrap();
        w.accept(2).unwrap();
        assert!(w.accept(1).is_err());
        assert!(w.accept(2).is_err());
    }

    #[test]
    fn allows_out_of_order_within_window() {
        let mut w = ReplayWindow::new();
        w.accept(5).unwrap();
        w.accept(3).unwrap();
        w.accept(4).unwrap();
        assert!(w.accept(3).is_err());
        w.accept(6).unwrap();
    }

    #[test]
    fn rejects_too_old() {
        let mut w = ReplayWindow::new();
        w.accept(2000).unwrap();
        assert!(w.accept(2000 - REPLAY_WINDOW_SIZE).is_err());
        w.accept(2000 - REPLAY_WINDOW_SIZE + 1).unwrap();
    }
}
