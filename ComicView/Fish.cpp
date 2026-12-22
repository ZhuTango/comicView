#include "Fish.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <cstdio>
#include <vector>
#include <random>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <dispatch/dispatch.h>
namespace {
// Fish Speech 1.5 dual autoregressive transformer, with FP16 weights and FP32 accumulation.
// The slow transformer predicts the first code and the fast one fills the other seven.
constexpr int D=1024, Context=2048, Vocab=102048, Semantic=100012, Codes=1000;
constexpr size_t Bytes=1069066240;
using Vec=std::array<float,D>;
using Half=_Float16;
struct Reader {
    const char* p;
    template<typename T> const T* take(size_t n) {
        auto result=reinterpret_cast<const T*>(p);p+=n*sizeof(T);return result;
    }
};

struct Matrix {
    const Half* weights;
    int rows,cols;
    void read(Reader& r,int m,int n) {
        rows=m;cols=n;weights=r.take<Half>(size_t(n)*m);
    }
    void mul(const float* x,float* y) const {
        dispatch_apply(4,DISPATCH_APPLY_AUTO,^(size_t t){
            int end=int(t+1)*rows/4;
            for(int j=int(t)*rows/4;j<end;j++) {
                float total=0;
                for(int i=0;i<cols;i++)total+=weights[j*cols+i]*x[i];
                y[j]=total;
            }
        });
    }
};
void norm(const Vec& x,const float* w,Vec& out) {
    float a=0;
    for(auto v:x)a+=v*v;
    float m=1/std::sqrt(a/D+1e-6f);
    for(int i=0;i<D;i++) out[i]=x[i]*w[i]*m;
}
struct Rotation {
    float c[32],s[32];
    Rotation(int pos) {
        for(int i=0;i<32;i++) {
            double a=pos*std::pow(1e6,-i/32.0);
            c[i]=std::cos(a);s[i]=std::sin(a);
        }
    }
    void apply(float* z) const {
        for(int i=0;i<32;i++,z+=2){
            float a=z[0],b=z[1];
            z[0]=a*c[i]-b*s[i];z[1]=b*c[i]+a*s[i];
        }
    }
};
struct Layer {
    Matrix qkv,output,w1,w3,w2;
    const float *an,*fn;
    std::vector<float> cache;
    void read(Reader& r,int len) {
        an=r.take<float>(D);fn=r.take<float>(D);
        qkv.read(r,1280,D);output.read(r,D,D);w1.read(r,4096,D);w3.read(r,4096,D);w2.read(r,D,4096);
        cache.resize(len*256);
    }
    void run(Vec& x,int pos,const Rotation& rot) {
        Vec z,tmp;
        float q[1280],a[4096],b[4096],score[Context];
        norm(x,an,z);qkv.mul(z.data(),q);
        for(int i=0;i<1152;i+=64)rot.apply(q+i);
        std::memcpy(&cache[pos*256],q+D,256*sizeof(float));
        for(int head=0;head<16;head++) {
            float mx=-1e30f,sum=0;
            const float* k=cache.data()+(head/8)*64;
            const float* query=q+64*head;
            for(int j=0;j<=pos;j++) {
                float v=0;
                for(int i=0;i<64;i++)v+=query[i]*k[j*256+i];
                score[j]=v*0.125f;mx=std::max(mx,score[j]);
            }
            for(int j=0;j<=pos;j++)sum+=(score[j]=std::exp(score[j]-mx));
            float* y=z.data()+head*64;
            std::fill(y,y+64,0);
            for(int j=0;j<=pos;j++) {
                float p=score[j]/sum;
                for(int i=0;i<64;i++)y[i]+=p*k[j*256+128+i];
            }
        }
        output.mul(z.data(),tmp.data());
        for(int i=0;i<D;i++)x[i]+=tmp[i];
        norm(x,fn,z);
        w1.mul(z.data(),a);w3.mul(z.data(),b);
        for(int i=0;i<4096;i++)a[i]=a[i]*b[i]/(1+std::exp(-a[i]));
        w2.mul(a,tmp.data());
        for(int i=0;i<D;i++)x[i]+=tmp[i];
    }
};
struct Model {
    const char* mapping;
    const Half *text,*code,*fast;
    Layer slowLayers[24],fastLayers[4];
    const float *sn,*fn;
    Matrix sout,fout;
    int pos=0,frames=0,prefix=0;
    int history[8][16];
    Vec hidden;
    std::mt19937 gen;
    bool load(const char* data) {
        mapping=data;
        Reader r{data};
        text=r.take<Half>(D*Vocab);code=r.take<Half>(8192*D);fast=r.take<Half>(D*1024);
        for(auto& l:slowLayers)l.read(r,Context);
        sn=r.take<float>(D);sout.read(r,1025,D);
        for(auto& l:fastLayers)l.read(r,8);
        fn=r.take<float>(D);fout.read(r,1024,D);
        return r.p==mapping+Bytes;
    }
    ~Model(){munmap((void*)mapping,Bytes);}
    int sample(float* logits,int group) {
        if(!group) logits[Codes]=logits[1024];
        int n=Codes+(group==0);
        std::array<int,Codes+1> order;
        for(int i=0;i<n;i++)order[i]=i;
        // The first (prefill) token is not in the 16-frame repetition window.
        if(frames==1)std::memset(history[group],0,sizeof(history[group]));
        for(int j=0;frames && j<16;j++){
            if(group==0 && frames<=16 && j>=frames-1)break;
            if(std::find(history[group],history[group]+j,history[group][j])!=history[group]+j)continue;
            auto& a=logits[history[group][j]];
            a=a<0?a*1.5f:a/1.5f;
        }
        std::sort(order.begin(),order.begin()+n,[&](int l,int r){return logits[l]>logits[r];});
        float mx=logits[order[0]],sum=0;
        for(int i=0;i<n;i++)sum+=(logits[i]=std::exp(logits[i]-mx));
        float total=0,p=0;int m=0;
        while(m<n) {
            auto &a=logits[order[m]];
            p+=a;
            if(m && p>sum*0.7f)break;
            total+=(a=std::pow(a,1/0.7f));m++;
        }
        float draw=std::generate_canonical<float,24>(gen)*total;
        int pick=0;
        while(pick+1<m && (draw-=logits[order[pick]])>0)pick++;
        int id=order[pick];
        if(frames)history[group][(frames-1)%16]=id;
        return id;
    }
    int input(int token,const int32_t* ids) {
        if(pos>=Context||token<0||token>=Vocab)return -1;
        for(int i=0;i<D;i++)hidden[i]=text[token*D+i];
        if(ids)for(int j=0;j<8;j++){
            if(ids[j]<0||ids[j]>=Codes)return -1;
            const Half *row=code+(1024*j+ids[j])*D;
            for(int i=0;i<D;i++)hidden[i]+=row[i];
        }
        Rotation rot(pos);
        for(auto& l:slowLayers)l.run(hidden,pos,rot);
        pos++;
        return 0;
    }
    int next(int32_t* ids) {
        float logits[1025];
        Vec z,x=hidden;
        norm(x,sn,z);sout.mul(z.data(),logits);
        ids[0]=sample(logits,0);
        // Mac generate_long drops the prefill frame and decodes the final
        // row too. The end token maps to zero in the first fast codebook.
        bool end=ids[0]==Codes;
        if(end)ids[0]=0;
        for(int j=0;j<8;j++){
            Rotation rot(j);
            if(j)for(int i=0;i<D;i++)x[i]=fast[ids[j-1]*D+i];
            for(auto& l:fastLayers)l.run(x,j,rot);
            if(j) {
                norm(x,fn,z);fout.mul(z.data(),logits);
                ids[j]=sample(logits,j);
            }
        }
        frames++;
        if(end)return input(100004,nullptr)==0?0:-1;
        return input(Semantic+ids[0],ids)==0?1:-1;
    }
};
}
void* fish_open(const char *path) {
    int fd=open(path,O_RDONLY);
    if(fd<0)return nullptr;
    struct stat st;
    if(fstat(fd,&st)||st.st_size!=Bytes){close(fd);return nullptr;}
    auto data=(const char*)mmap(nullptr,Bytes,PROT_READ,MAP_PRIVATE,fd,0);
    close(fd);
    if(data==MAP_FAILED)return nullptr;
    Model* m=new Model();
    if(!m->load(data)){delete m;return nullptr;}
    return m;
}
void fish_close(void* p){delete static_cast<Model*>(p);}
void fish_reset(void* p,uint32_t seed,int continuation,int prompt_length){
    auto m=static_cast<Model*>(p);
    // Keep previous dialogue turns in the KV cache when the next generation fits.
    if(!continuation || m->pos+prompt_length+1024>Context)m->pos=m->prefix;
    m->frames=0;
    m->gen.seed(seed);
}
int fish_input(void* p,int token,const int32_t *ids){return static_cast<Model*>(p)->input(token,ids);}
int fish_next(void* p,int32_t *ids){return static_cast<Model*>(p)->next(ids);}
int fish_load_prefix(void* p,const char* path) {
    auto m=static_cast<Model*>(p);
    FILE* file=std::fopen(path,"rb");
    if(!file)return -1;
    // Each reference has its own frame count. Infer it from the 24 KV layers.
    std::fseek(file,0,SEEK_END);
    long bytes=std::ftell(file);
    std::rewind(file);
    constexpr long stride=24*256*sizeof(float);
    if(bytes<=0 || bytes%stride || bytes/stride>=Context/2){std::fclose(file);return -1;}
    int prefix=int(bytes/stride);
    bool valid=true;
    for(auto& l:m->slowLayers)
        valid=valid && std::fread(l.cache.data(),sizeof(float),prefix*256,file)==prefix*256;
    std::fclose(file);
    if(!valid)return -1;
    m->prefix=prefix;
    return Context-prefix;
}

// torchaudio.functional.resample defaults: sinc_interp_hann, 6 zero crossings,
// rolloff 0.99. 44100:24000 reduces to 147:80.
void fish_resample(const float *pcm,int32_t length,float *output) {
    constexpr double scale=0.99*80/147, pi=3.141592653589793;
    constexpr int radius=12;
    static const auto kernel=[]{
        std::array<std::array<float,2*radius+1>,80> result{};
        for(int phase=0;phase<80;phase++){
            for(int k=-radius;k<=radius;k++){
                double t=(k-phase/80.0)*scale;
                if(std::abs(t)>=6)continue;
                double w=std::cos(pi*t/12);
                result[phase][k+radius]=scale*w*w*(t==0?1:std::sin(pi*t)/(pi*t));
            }
        }
        return result;
    }();
    for(int i=0;i<(length*80+146)/147;i++){
        int pos=i*147/80;
        auto& weights=kernel[i*147%80];
        float y=0;
        for(int j=std::max(0,pos-radius);j<std::min(length,pos+radius+1);j++)
            y+=pcm[j]*weights[j-pos+radius];
        output[i]=std::max(-1.f,std::min(1.f,y));
    }
}
