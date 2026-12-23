"""DeepFilterNet3: removes everything that is not a voice. Not for music.

The features and the filter follow libDF (https://github.com/Rikorose/DeepFilterNet, MIT or Apache-2.0).
"""
import numpy as np

from .spectrum import BINS, SIZE

MODEL = "deepfilternet3"
BANDS, FILTER_BINS, ORDER, AHEAD = 32, 96, 5, 2
KEEP = 0.99  # memory of the running averages, about one second
WARM, CHUNK, LATER = 200, 1000, 8  # frames: heard again before a chunk, a chunk, seen after it


def _bands():
    """Frequency bins per band, as in libDF: equal steps on the ERB scale, at least two bins each."""
    q = 24.7 * 9.265
    top = 9.265 * np.log(1 + 24000 / q)
    out, before, over = [], 0, 0
    for i in range(1, BANDS + 1):
        edge = round(q * (np.exp(i * top / BANDS / 9.265) - 1) / (48000 / SIZE))
        n = edge - before - over
        over = max(0, 2 - n)
        out.append(max(2, n))
        before = edge
    out[-1] += BINS - sum(out)
    return np.array(out)


WIDTHS = _bands()
STARTS = np.r_[0, WIDTHS.cumsum()[:-1]]


class Speech:
    """Takes spectra of one channel in any number of frames; gives the same frames back, a little later."""

    def __init__(self, session, strength):
        self.session = session
        # The noise that stays: a trace of it sounds more natural than silence between the words.
        self.rest = 0.0 if strength >= 1 else 10 ** (-(6 + 34 * strength) / 20)
        self.level = np.linspace(-60, -90, BANDS, dtype=np.float32)
        self.size = np.linspace(0.001, 0.0001, FILTER_BINS, dtype=np.float32)
        self.spec = np.zeros((0, BINS), np.complex64)
        self.erb = np.zeros((0, BANDS), np.float32)
        self.low = np.zeros((0, FILTER_BINS), np.complex64)
        self.done = 0  # frames at the start of the buffers that were already given back

    def _features(self, spec):
        db = 10 * np.log10(np.add.reduceat(np.abs(spec) ** 2, STARTS, 1) / WIDTHS + 1e-10)
        low = spec[:, :FILTER_BINS]
        size, erb, unit = np.abs(low), np.empty_like(db), np.empty_like(low)
        for i in range(len(spec)):
            self.level = db[i] * (1 - KEEP) + self.level * KEEP
            self.size = size[i] * (1 - KEEP) + self.size * KEEP
            erb[i] = (db[i] - self.level) / 40
            unit[i] = low[i] / np.sqrt(self.size)
        self.spec = np.concatenate([self.spec, spec])
        self.erb = np.concatenate([self.erb, erb.astype(np.float32)])
        self.low = np.concatenate([self.low, unit])

    def __call__(self, spec, last=False):
        self._features(spec)
        out = []
        while len(self.spec) - self.done >= CHUNK + LATER or (last and len(self.spec) > self.done):
            out.append(self._chunk())
        return np.concatenate(out) if out else np.zeros((0, BINS), np.complex64)

    def _chunk(self):
        end = min(self.done + CHUNK, len(self.spec))
        stop = min(end + LATER, len(self.spec))
        noisy = self.spec[:stop]
        # The model sees two frames into the future.
        shift = lambda x: np.concatenate([x[AHEAD:stop], np.zeros((AHEAD, x.shape[1]), x.dtype)])  # noqa: E731
        erb, low = shift(self.erb[:stop]), shift(self.low[:stop])
        gains, coefs = self.session.run(["gains", "coefs"], {
            "feat_erb": erb[None, None], "feat_spec": np.stack([low.real, low.imag])[None]})
        clean = noisy * np.repeat(gains.reshape(stop, BANDS), WIDTHS, 1)
        c = coefs.reshape(stop, FILTER_BINS, ORDER, 2)
        c = c[..., 0] + 1j * c[..., 1]
        padded = np.pad(noisy[:, :FILTER_BINS], ((ORDER - 1 - AHEAD, AHEAD), (0, 0)))
        clean[:, :FILTER_BINS] = sum(padded[i:i + stop] * c[..., i] for i in range(ORDER))
        out = (clean * (1 - self.rest) + noisy * self.rest)[self.done:end]
        cut = max(0, end - WARM)
        self.spec, self.erb, self.low = self.spec[cut:], self.erb[cut:], self.low[cut:]
        self.done = end - cut
        return out.astype(np.complex64)
