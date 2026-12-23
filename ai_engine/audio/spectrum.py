"""Short-time spectra of sound that arrives in blocks, and back again without any delay.

One frame is 960 samples (20 ms) and starts every 480 samples (10 ms), at 48 kHz.
"""
import numpy as np

RATE, SIZE, HOP = 48000, 960, 480
BINS = SIZE // 2 + 1
WINDOW = np.sin(np.pi / 2 * np.sin(np.pi * (np.arange(SIZE) + 0.5) / SIZE) ** 2).astype(np.float32)


class Analysis:
    """Samples (channels, n) in, spectra (channels, frames, BINS) out. n must be a multiple of HOP."""

    def __init__(self, channels):
        self.before = np.zeros((channels, HOP), np.float32)

    def __call__(self, x):
        x = np.concatenate([self.before, x], 1)
        self.before = x[:, -HOP:].copy()
        frames = np.lib.stride_tricks.sliding_window_view(x, SIZE, axis=1)[:, ::HOP]
        return (np.fft.rfft(frames * WINDOW) / SIZE).astype(np.complex64)


class Synthesis:
    """The reverse. Its first HOP samples belong to the time before the sound started."""

    def __init__(self, channels):
        self.tail = np.zeros((channels, HOP), np.float32)

    def __call__(self, spec):
        x = (np.fft.irfft(spec, SIZE) * SIZE).astype(np.float32) * WINDOW
        out = x[..., :HOP].copy()
        out[:, 1:] += x[:, :-1, HOP:]
        out[:, 0] += self.tail
        self.tail = x[:, -1, HOP:].copy()
        return out.reshape(len(x), -1)
