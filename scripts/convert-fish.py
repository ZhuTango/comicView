import sys,os,json,torch,tiktoken,glob,numpy as np,base64,hashlib
from pathlib import Path
from fish_speech.tokenizer import FishTokenizer
torch.set_num_threads(5)
root=Path(sys.argv[1])
out=Path(sys.argv[2]);out.mkdir(exist_ok=True)
def weights(name,sha):
 p=root/name
 with open(p,'rb') as f: assert hashlib.file_digest(f,'sha256').hexdigest()==sha
 return torch.load(p,map_location='cpu',weights_only=True,mmap=True)
tok=FishTokenizer(str(root/'tokenizer.tiktoken'))
def ar():
 w=weights('model.pth','918dc960372cc1b77bbafb14c48ef7a1634ecf75d4eb85b78607223b780d6001')
 b=open(out/'fish.bin','wb')
 def put(t): t.detach().contiguous().numpy().tofile(b)
 def matrix(t): put(t.half())
 for name in ['embeddings','codebook_embeddings','fast_embeddings']:put(w[name+'.weight'].half())
 for prefix,layers in [('',24),('fast_',4)]:
  for i in range(layers):
   key=prefix+'layers.'+str(i)+'.'
   for name in ['attention_norm','ffn_norm']:put(w[key+name+'.weight'].float())
   for name in ['attention.wqkv','attention.wo','feed_forward.w1','feed_forward.w3','feed_forward.w2']:matrix(w[key+name+'.weight'])
  put(w[prefix+'norm.weight'].float())
  o=w[prefix+'output.weight']
  matrix(o if prefix else torch.cat([o[100012:101036],o[100004:100005]]))
 print('size',b.tell())
 b.close()
 import shutil
 shutil.copy(root/'tokenizer.tiktoken',out)
 print('prompt',tok.encode('<|im_start|>system\nSpeak out the provided text.<|im_end|><|im_start|>user\n'),tok.encode('<|im_end|><|im_start|>assistant\n<|voice|>'))
def decoder():
 from fish_speech.models.vqgan.modules.firefly import HiFiGANGenerator
 from fish_speech.models.vqgan.modules.fsq import DownsampleFiniteScalarQuantize
 state=weights('firefly-gan-vq-fsq-8x1024-21hz-generator.pth','01b81dbf753224a156c3fe139b88bf0b9a0f54b11bee864f95e66511c3ccd754')
 class Decoder(torch.nn.Module):
  def __init__(self):
   super().__init__()
   self.quantizer=DownsampleFiniteScalarQuantize(n_codebooks=1,n_groups=8,levels=[8,5,5,5])
   self.head=HiFiGANGenerator(hop_length=512,upsample_rates=[8,8,2,2,2],upsample_kernel_sizes=[16,16,4,4,4],resblock_kernel_sizes=[3,7,11],resblock_dilation_sizes=[[1,3,5]]*3,num_mels=512,upsample_initial_channel=512,pre_conv_kernel_size=13,post_conv_kernel_size=13)
   self.load_state_dict({k:v for k,v in state.items() if k.startswith(('quantizer.','head.'))})
   self.head.remove_parametrizations()
  def forward(self,z):
   return self.head(self.quantizer.upsample(z))
 m=Decoder().eval()
 with torch.no_grad():
  table=m.quantizer.residual_fsq.get_output_from_indices(torch.arange(1000)[None,None,:,None].expand(8,1,-1,1))
  print(table.shape)
  table.reshape(1000,8,64).permute(1,0,2).contiguous().numpy().tofile(out/'fsq.bin')
  x=torch.randn(1,512,64)
  j=torch.jit.trace(m,x,check_trace=False)
  print(j(x).shape)
  import coremltools as ct
  ml=ct.convert(j,inputs=[ct.TensorType(name='features',shape=x.shape,dtype=np.float32)],outputs=[ct.TensorType(name='audio',dtype=np.float32)],minimum_deployment_target=ct.target.iOS17,skip_model_load=True)
  ml.save(str(out/'Firefly.mlpackage'))
if __name__=='__main__':
 if 'ar' in sys.argv:ar()
 if 'decoder' in sys.argv:decoder()
