import os
import urllib.request
import torch
import torch.nn as nn
import torch.nn.functional as F
import coremltools as ct

MODEL_URL = "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesr-general-x4v3.pth"
WEIGHTS_PATH = "realesr-general-x4v3.pth"
OUT_PATH = "Sources/RealESRGAN.mlpackage"

class SRVGGNetCompact(nn.Module):
    def __init__(self, num_in_ch=3, num_out_ch=3, num_feat=64, num_conv=32, upscale=4):
        super().__init__()
        self.upscale = upscale
        self.body = nn.ModuleList()
        self.body.append(nn.Conv2d(num_in_ch, num_feat, 3, 1, 1))
        self.body.append(nn.PReLU(num_parameters=num_feat))
        for _ in range(num_conv):
            self.body.append(nn.Conv2d(num_feat, num_feat, 3, 1, 1))
            self.body.append(nn.PReLU(num_parameters=num_feat))
        self.body.append(nn.Conv2d(num_feat, num_out_ch * upscale * upscale, 3, 1, 1))
        self.upsampler = nn.PixelShuffle(upscale)

    def forward(self, x):
        out = x
        for layer in self.body:
            out = layer(out)
        out = self.upsampler(out)
        base = F.interpolate(x, scale_factor=self.upscale, mode="nearest")
        out = out + base
        return torch.clamp(out, 0.0, 1.0) * 255.0

if not os.path.exists(WEIGHTS_PATH):
    print("Downloading Real-ESRGAN v3 weights...")
    urllib.request.urlretrieve(MODEL_URL, WEIGHTS_PATH)

model = SRVGGNetCompact()
ckpt = torch.load(WEIGHTS_PATH, map_location="cpu")
state = ckpt["params"] if "params" in ckpt else ckpt
model.load_state_dict(state, strict=True)
model.eval()

example_input = torch.rand(1, 3, 256, 256)
traced = torch.jit.trace(model, example_input)

mlmodel = ct.convert(
    traced,
    inputs=[ct.ImageType(name="input", shape=(1, 3, 256, 256), scale=1.0 / 255.0, color_layout=ct.colorlayout.RGB)],
    outputs=[ct.ImageType(name="output", color_layout=ct.colorlayout.RGB)],
    compute_precision=ct.precision.FLOAT16,
    minimum_deployment_target=ct.target.iOS16,
)
mlmodel.save(OUT_PATH)
print("Saved CoreML model to", OUT_PATH)
