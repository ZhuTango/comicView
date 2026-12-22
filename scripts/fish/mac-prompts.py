"""Encode the same fixed Fish 1.5 references used by ListenBook on macOS."""
import os, sys
from pathlib import Path
import torch
import torchaudio
import json

root = Path(os.environ["LISTENBOOK_ENGINE_DIR"])
assets = Path(sys.argv[1])
sys.path.insert(0, str(root / "upstream"))
from fish_speech.models.text2semantic.inference import encode_tokens, Conversation, Message, TextPart
from fish_speech.models.vqgan.inference import load_model
from fish_speech.tokenizer import FishTokenizer

with torch.inference_mode():
    tok = FishTokenizer(str(root / "model/tokenizer.tiktoken"))
    system = Conversation(messages=[Message(role="system", parts=[TextPart(text="Speak out the provided text.")],
                                             cal_loss=False)]).encode_for_inference(tokenizer=tok, num_codebooks=8)
    codec = load_model("firefly_gan_vq", str(root / "model/firefly-gan-vq-fsq-8x1024-21hz-generator.pth"), "cpu")
    for voice in json.loads((assets / "voices.json").read_text())["fishspeech"]:
        name = voice["id"].split(":")[-1]
        audio, rate = torchaudio.load(str(assets / voice["reference"]))
        audio = torchaudio.functional.resample(audio, rate, codec.spec_transform.sample_rate)
        codes, lengths = codec.encode(audio.unsqueeze(0), torch.tensor([audio.shape[-1]]))
        prompt = encode_tokens(tok, voice["transcript"], "cpu", codes[0, :, :int(lengths[0])], 8)
        data = torch.cat([system, prompt], dim=1).T.contiguous().int()
        print(name, data.shape, data[:16,0], data[-2:])
        data.numpy().tofile(Path(__file__).with_name(name + ".prompt"))
