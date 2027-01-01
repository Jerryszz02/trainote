#!/usr/bin/env python3
"""Convert the pinned NextViT food classifier locally. Does not download any files."""
import argparse
import hashlib
from pathlib import Path

import coremltools as ct
import timm
import torch
from safetensors.torch import load_file

REVISION = "991ca4618a15dda286db900cb7e661a85b5f2e59"
CHECKSUM = "4362726e41c9116aa15b497d70f4eafcb17509bd591fb4752181ba3b44f8b889"


class NormalizedImage(torch.nn.Module):
    def __init__(self, model, config):
        super().__init__()
        self.model = model
        for key in ("mean", "std"):
            self.register_buffer(key, torch.tensor(config[key]).view(1, 3, 1, 1))

    def forward(self, image):
        return self.model((image - self.mean) / self.std)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("output_directory", type=Path)
    args = parser.parse_args()
    if hashlib.sha256(args.checkpoint.read_bytes()).hexdigest() != CHECKSUM:
        parser.error(f"Expected NextViT v1 model.safetensors at revision {REVISION}")
    output = args.output_directory / "FoodGateNextViT.mlpackage"
    if output.exists():
        parser.error("Use a fresh output directory.")
    args.output_directory.mkdir(parents=True, exist_ok=True)
    model = timm.create_model("nextvit_small.bd_ssld_6m_in1k_384", pretrained=False, num_classes=2)
    model.load_state_dict(load_file(str(args.checkpoint)))
    config = timm.data.resolve_data_config(model.pretrained_cfg)
    if config["input_size"] != (3, 384, 384) or config["crop_pct"] != 1:
        parser.error("Unexpected preprocessing. Check the pinned timm version.")
    # Export standard matrix products instead of a platform-specific fused attention op.
    for layer in model.modules():
        if hasattr(layer, "fused_attn"):
            layer.fused_attn = False
    wrapper = NormalizedImage(model, config).eval()
    example = torch.zeros(1, 3, 384, 384)
    with torch.no_grad():
        traced = torch.jit.trace(wrapper, example)
    converted = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=example.shape, scale=1/255,
                             color_layout=ct.colorlayout.RGB)],
        outputs=[ct.TensorType(name="logits")],
        minimum_deployment_target=ct.target.iOS17,
        convert_to="mlprogram",
        skip_model_load=True,
    )
    converted.author = "Daniel Bourke"
    converted.license = "Apache-2.0"
    converted.short_description = (
        "Food or drink classifier converted from NextViT v1. Output order: food, other."
    )
    converted.save(str(output))


if __name__ == "__main__":
    main()
