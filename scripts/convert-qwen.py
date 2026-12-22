"""Pack official Qwen3-TTS-12Hz-1.7B-CustomVoice into the mmap layout in Qwen.cpp."""
import hashlib, json, sys
from pathlib import Path
from safetensors import safe_open
import torch

src = Path(sys.argv[1])
out = Path('Vendor/Qwen')
out.mkdir(exist_ok=True)
def digest(file):
    with open(file,'rb') as f:
        return hashlib.file_digest(f,'sha256').hexdigest()

vocab=json.loads((src/'vocab.json').read_text())
visible=list(range(33,127))+list(range(161,173))+list(range(174,256))
others=[i for i in range(256) if i not in visible]
symbols={i:chr(i) for i in visible}
symbols.update({i:chr(256+j) for j,i in enumerate(others)})
with open(out/'bpe.bin','wb') as f:
    def put(n):
        assert 0<=n<151936
        f.write(n.to_bytes(4,'little'))
    for i in range(256):
        put(vocab[symbols[i]])
    for line in (src/'merges.txt').read_text().splitlines():
        a,b=line.split()
        for tok in (a,b,a+b): put(vocab[tok])

weights=src/'model.safetensors'
assert digest(weights)=='38b1d5971bdbd982b561cccec982669a53b0537c3cf5e9bd4778ed07bb2f5137'
torch.set_num_threads(4)
with safe_open(weights,framework='pt') as model, open(out/'q8.tmp','wb') as q8, open(out/'q4.tmp','wb') as q4:
    remaining=set(model.keys())
    def write(key):
        name='talker.'+key
        remaining.remove(name)
        for chunk in model.get_tensor(name).split(512):
            x=chunk.float()
            assert torch.isfinite(x).all(),name
            if x.ndim == 1:
                for f in (q8,q4):
                    x.half().numpy().tofile(f)
                continue
            # Store independent blocks of 64 columns. Q4 nibbles pair columns i and i+32.
            x=x.reshape(-1,64)
            lo,hi=torch.aminmax(x,dim=1,keepdim=True)
            scale=torch.maximum(-lo,hi).clamp_min(1e-8)/127
            values=(x/scale).round().clamp(-127,127).to(torch.int8)
            torch.cat((scale.half().view(torch.int8),values),dim=1).numpy().tofile(q8)
            scale=(hi-lo).clamp_min(1e-8)/15
            offset=lo+8*scale
            values=((x-lo)/scale).round().clamp(0,15).to(torch.uint8)
            packed=values[:,:32] | (values[:,32:]<<4)
            torch.cat((scale.half().view(torch.uint8),offset.half().view(torch.uint8),packed),dim=1).numpy().tofile(q4)
    for pre,count in [('',28),('code_predictor.',5)]:
        for i in range(count):
            p=f'{pre}model.layers.{i}.'
            for layer in ['input_layernorm','self_attn.q_norm','self_attn.k_norm',
                          'self_attn.q_proj','self_attn.k_proj','self_attn.v_proj','self_attn.o_proj',
                          'post_attention_layernorm','mlp.gate_proj','mlp.up_proj','mlp.down_proj']:
                write(p+layer+'.weight')
        write(pre+'model.norm.weight')
    for layer in ['text_projection.linear_fc1','text_projection.linear_fc2','code_predictor.small_to_mtp_projection']:
        write(layer+'.weight')
        write(layer+'.bias')
    for layer in ['model.text_embedding','model.codec_embedding','codec_head']:
        write(layer+'.weight')
    for i in range(15):
        write(f'code_predictor.model.codec_embedding.{i}.weight')
        write(f'code_predictor.lm_head.{i}.weight')
    assert not remaining,remaining
    print(q8.tell(),q4.tell())
for name in ('q8','q4'):
    (out/(name+'.tmp')).replace(out/(name+'.bin'))
