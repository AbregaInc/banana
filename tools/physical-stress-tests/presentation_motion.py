"""Measure displacement of the same visible edges in two recorded frames."""
import numpy as np
from scipy.fft import irfft, next_fast_len, rfft


def translation(reference, frame):
    """Horizontal displacement in pixels. Transpose both images to measure vertical motion."""
    left = np.diff(reference.astype(float), axis=1)[::2]
    right = np.diff(frame.astype(float), axis=1)[::2]
    width = left.shape[1]
    length = next_fast_len(2 * width)
    correlation = irfft((rfft(right, n=length, axis=1) * rfft(left, n=length, axis=1).conj()).sum(axis=0), length)
    offsets = np.arange(-round(0.6 * width), round(0.6 * width) + 1)
    begin = np.maximum(0, -offsets)
    end = np.minimum(width, width - offsets)
    energy_a = np.r_[0, np.cumsum((left * left).sum(axis=0))]
    energy_b = np.r_[0, np.cumsum((right * right).sum(axis=0))]
    denominator = np.sqrt(np.maximum(0, (energy_a[end] - energy_a[begin]) *
                                      (energy_b[end + offsets] - energy_b[begin + offsets])))
    scores = correlation[offsets % length] / np.maximum(denominator, 1e-8)
    best = int(np.argmax(scores))
    lag = int(offsets[best])
    alternate = max(scores[np.abs(offsets - lag) > 3])
    return lag, float(scores[best]), float(scores[best] - alternate)
