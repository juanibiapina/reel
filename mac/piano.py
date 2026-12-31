# /// script
# requires-python = "==3.12.*"
# dependencies = ["torch==2.7.0", "coremltools==9.0", "numpy<2.3", "scikit-learn==1.5.1", "setuptools<80",
#                 "piano_transcription_inference==0.0.6", "audioread", "mido", "librosa", "matplotlib"]
# ///
"""Makes Piano.mlpackage, the network that hears which notes a piano plays: uv run mac/piano.py OUT

It is the note model of "High-resolution Piano Transcription with Pedals by Regressing Onset and Offset Times"
(Kong et al., ByteDance), https://zenodo.org/records/4034264, under CC BY 4.0. In 16 bits it is as right as in
32. With its weights in 8 bits it takes 30 times as long.
"""
import hashlib
import sys
import tempfile
import urllib.request

import coremltools as ct
import numpy as np
import torch
from piano_transcription_inference.models import Regress_onset_offset_frame_velocity_CRNN

WEIGHTS = "https://zenodo.org/api/records/4034264/files/CRNN_note_F1=0.9677_pedal_F1=0.9186.pth/content"
SHA256 = "c3fa9730725bf4a762f1c14bc80cd5986eacda01b026f5a4a2525cd607876141"


class Heard(torch.nn.Module):
    def __init__(self, net):
        super().__init__()
        self.net = net

    def forward(self, sound):
        o = self.net(sound)
        return torch.cat((o["reg_onset_output"], o["frame_output"], o["velocity_output"]), 0)


with tempfile.NamedTemporaryFile(suffix=".pth") as f:
    f.write(urllib.request.urlopen(WEIGHTS).read())
    f.flush()
    f.seek(0)
    if hashlib.file_digest(f, "sha256").hexdigest() != SHA256:
        sys.exit("Zenodo gave something other than the weights.")
    weights = torch.load(f.name, map_location="cpu", weights_only=True)["model"]["note_model"]

net = Regress_onset_offset_frame_velocity_CRNN(100, 88)
net.load_state_dict(weights, strict=False)
with torch.no_grad():
    traced = torch.jit.trace(Heard(net).eval(), torch.randn(1, 160000) * 0.1, check_trace=False)
ct.convert(
    traced,
    inputs=[ct.TensorType(name="sound", shape=(1, 160000))],
    outputs=[ct.TensorType(name="heard", dtype=np.float32)],
    minimum_deployment_target=ct.target.macOS15,
    compute_precision=ct.precision.FLOAT16,
).save(sys.argv[1])
