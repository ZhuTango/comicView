"""Convert Qwen3-TTS-Tokenizer-12Hz decoder weights to a causal 64-frame Core ML graph."""
import sys
import torch
import torch.nn.functional as F
from safetensors.torch import load_file
import coremltools as ct
import numpy as np

w = {k[8:]: v for k,v in load_file(sys.argv[1]).items() if k.startswith('decoder.')}
with open("Vendor/Qwen/rvq.bin","wb") as out:
    for i in range(16):
        p = "quantizer.rvq_" + ("rest." if i else "first.")
        b = p + f"vq.layers.{max(i-1,0)}._codebook."
        table = w[b+"embedding_sum"]/w[b+"cluster_usage"][:,None].clamp(min=1e-5)
        F.linear(table,w[p+"output_proj.weight"][:,:,0]).numpy().tofile(out)

def conv(x,p,d=1,g=1,s=0):
    a,b = w[p+".conv.weight"],w[p+".conv.bias"]
    if s:
        return F.conv_transpose1d(x,a,b,stride=s)[:,:,:x.size(2)*s]
    return F.conv1d(F.pad(x,((a.size(2)-1)*d,0)),a,b,dilation=d,groups=g)

def linear(x,p):
    return F.linear(x,w[p+".weight"],w.get(p+".bias"))

def rms(x,p):
    return x * torch.rsqrt(x.square().mean(-1,keepdim=True)+1e-5) * w[p+".weight"]

def snake(x,p):
    a,b = (w[p+"."+n].exp()[None,:,None] for n in ("alpha","beta"))
    return x + torch.sin(a*x).square()/(b+1e-9)

N=64
theta = torch.outer(torch.arange(N),10000**(-torch.arange(32)/32))
mask = torch.full((N,N),-10000.).triu(1)
def heads(x):
    return x.reshape(1,N,16,64).transpose(1,2)
def rope(x):
    a,b=heads(x).chunk(2,-1)
    c,s=theta.cos(),theta.sin()
    return torch.cat((a*c-b*s,b*c+a*s),-1)

class Decoder(torch.nn.Module):
    def forward(self,x):
        x=linear(conv(x,"pre_conv").transpose(1,2),"pre_transformer.input_proj")
        for i in range(8):
            p=f"pre_transformer.layers.{i}."
            h=rms(x,p+"input_layernorm")
            q,k,v=[linear(h,p+"self_attn."+a+"_proj") for a in "qkv"]
            scores=rope(q)@rope(k).transpose(-1,-2)/8+mask
            y=(scores.softmax(-1)@heads(v)).transpose(1,2).reshape(1,N,1024)
            x=x+linear(y,p+"self_attn.o_proj")*w[p+"self_attn_layer_scale.scale"]
            h=rms(x,p+"post_attention_layernorm")
            y=F.silu(linear(h,p+"mlp.gate_proj"))*linear(h,p+"mlp.up_proj")
            x=x+linear(y,p+"mlp.down_proj")*w[p+"mlp_layer_scale.scale"]
        x=linear(rms(x,"pre_transformer.norm"),"pre_transformer.output_proj").transpose(1,2)
        for i in range(2):
            x=conv(x,f"upsample.{i}.0",s=2)
            p=f"upsample.{i}.1."
            y=conv(x,p+"dwconv",g=1024).transpose(1,2)
            y=F.layer_norm(y,(1024,),w[p+"norm.weight"],w[p+"norm.bias"],1e-6)
            x=x+(linear(F.gelu(linear(y,p+"pwconv1")),p+"pwconv2")*w[p+"gamma"]).transpose(1,2)
        x=conv(x,"decoder.0")
        for i,s in enumerate([8,5,4,3],1):
            p=f"decoder.{i}.block."
            x=conv(snake(x,p+"0"),p+"1",s=s)
            for j,d in enumerate([1,3,9],2):
                b=p+str(j)+"."
                y=conv(snake(x,b+"act1"),b+"conv1",d)
                x=x+conv(snake(y,b+"act2"),b+"conv2")
        return conv(snake(x,"decoder.5"),"decoder.6").clamp(-1,1)

if __name__=="__main__":
    example=torch.zeros(1,512,N)
    traced=torch.jit.trace(Decoder().eval(),example,check_trace=False)
    model=ct.convert(traced,inputs=[ct.TensorType(name="features",shape=example.shape,dtype=np.float32)],
                     outputs=[ct.TensorType(name="audio",dtype=np.float32)],minimum_deployment_target=ct.target.iOS17,
                     compute_precision=ct.precision.FLOAT16,skip_model_load=True)
    model.save("ComicView/QwenDecoder.mlpackage")
