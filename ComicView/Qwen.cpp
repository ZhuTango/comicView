// Qwen3-TTS 12Hz CustomVoice 1.7B. Block layout from scripts/convert-qwen.py.
#if defined(__aarch64__)
#include <arm_neon.h>
#include <sys/sysctl.h>
#endif
#include "Qwen.h"
#include <algorithm>
#include <cmath>
#include <random>
#include <vector>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <dispatch/dispatch.h>
namespace {
using Half = _Float16;
constexpr int D = 2048, KV = 1024, limit = 4608;
struct Reader {
    const Half *cursor;
    int bits;
    const Half *take(size_t n) {
        auto p = cursor;
        cursor += n;
        return p;
    }
};

struct Activation {
    int8_t q[64];
    float scale, sum;
    void encode(const float *x) {
        float peak=1e-12f;
        sum=0;
        for(int i=0;i<64;i++) {
            peak=std::max(peak,std::abs(x[i]));
            sum+=x[i];
        }
        scale=peak/127;
        float inv=127/peak;
        for(int i=0;i<64;i++) q[i]=int8_t(std::nearbyint(x[i]*inv));
    }
};

// 64-column blocks. Keep the weights packed even during matrix multiplication.
template<bool four> inline int scalarDot(const Half *block,const Activation &a) {
    auto w=reinterpret_cast<const int8_t*>(block+(four?2:1));
    int total=0;
    for(int i=0;i<64;i++) {
        int weight=four ? ((uint8_t(w[i%32])>>(i/32*4))&15)-8 : w[i];
        total+=weight*a.q[i];
    }
    return total;
}

#if defined(__aarch64__)
template<bool four> __attribute__((target("dotprod"))) inline int armDot(const Half *block,const Activation &a) {
    auto w=reinterpret_cast<const int8_t*>(block+(four?2:1));
    int total=0;

    int32x4_t acc=vdupq_n_s32(0);
    if constexpr(four) {
        for(int i=0;i<32;i+=16) {
            auto b=vld1q_s8(w+i);
            auto lo=vsubq_s8(vandq_s8(b,vdupq_n_s8(15)),vdupq_n_s8(8));
            auto hi=vshrq_n_s8(veorq_s8(b,vdupq_n_s8(-128)),4);
            acc=vdotq_s32(acc,lo,vld1q_s8(a.q+i));
            acc=vdotq_s32(acc,hi,vld1q_s8(a.q+i+32));
        }
    } else {
        for(int i=0;i<64;i+=16) acc=vdotq_s32(acc,vld1q_s8(w+i),vld1q_s8(a.q+i));
    }
    total=vaddvq_s32(acc);
    return total;
}
template<bool four> __attribute__((target("dotprod")))
float armRow(const Half *p,const Activation *a,int blocks) {
    float sum=0;
    for(int i=0;i<blocks;i++,p+=four?18:33) {
        int total=armDot<four>(p,a[i]);
        sum+=total*(a[i].scale*float(p[0]))+(four?a[i].sum*float(p[1]):0.f);
    }
    return sum;
}
bool dotAvailable() {
    static const bool available=[]{
        int flag=0;
        size_t size=sizeof(flag);
        return sysctlbyname("hw.optional.arm.FEAT_DotProd",&flag,&size,nullptr,0)==0 && flag;
    }();
    return available;
}
#endif
struct Matrix {
    const Half *w;
    int rows, blocks, stride;
    void read(Reader &r,int m,int n) {
        rows=m; blocks=n/64; stride=r.bits==4 ? 18 : 33;
        w=r.take(size_t(rows)*blocks*stride);
    }
    void embedding(int id,float *out) const {
        const Half *p=w+id*blocks*stride;
        for(int b=0;b<blocks;b++,p+=stride) {
            bool four=stride==18;
            auto q=reinterpret_cast<const int8_t*>(p+(four?2:1));
            for(int i=0;i<64;i++) {
                int v=four ? ((uint8_t(q[i%32])>>(i/32*4))&15)-8 : q[i];
                out[64*b+i]=v*float(p[0])+(four?float(p[1]):0.f);
            }
        }
    }
    template<bool four> void run(const Activation *a,float *y) const {
        constexpr int step=four?18:33;
        dispatch_apply(4,DISPATCH_APPLY_AUTO,^(size_t t){
            for(int j=int(t)*rows/4;j<int(t+1)*rows/4;j++) {
                auto p=w+j*blocks*step;
#if defined(__aarch64__)
                if(dotAvailable()) {
                    y[j]=armRow<four>(p,a,blocks);
                    continue;
                }
#endif
                float sum=0;
                for(int i=0;i<blocks;i++,p+=step) {
                    int total=scalarDot<four>(p,a[i]);
                    sum+=total*(a[i].scale*float(p[0]))+(four?a[i].sum*float(p[1]):0.f);
                }
                y[j]=sum;
            }
        });
    }
    void mul(const float *x,float *y) const {
        Activation a[3*D/64];
        for(int i=0;i<blocks;i++) a[i].encode(x+i*64);
        if(stride==18) run<true>(a,y);
        else run<false>(a,y);
    }
};
void norm(const float *x, const Half *w, float *out, int n) {
    float sq=0;
    for(int i=0;i<n;i++) sq+=x[i]*x[i];
    float factor=1/std::sqrt(sq/n+1e-6f);
    for(int i=0;i<n;i++) out[i]=x[i]*factor*w[i];
}
struct Rotation {
    float c[64],s[64];
    Rotation(int pos) {
        for(int i=0;i<64;i++) {
            double theta=pos*std::pow(1e6,-i/64.0);
            c[i]=std::cos(theta); s[i]=std::sin(theta);
        }
    }
    void apply(float *z,const Half *w) const {
        norm(z,w,z,128);
        for(int i=0;i<64;i++) {
            float a=z[i], b=z[i+64];
            z[i]=a*c[i]-b*s[i]; z[i+64]=b*c[i]+a*s[i];
        }
    }
};
struct Scratch {
    float tmp[D], qkv[4096], att[D], mlp[12288], scores[limit];
};
struct Layer {
    Matrix qkv,output,gateUp,down;
    const Half *inputNorm,*qn,*kn,*postNorm;
    std::vector<float> cache;
    void read(Reader &r,int d) {
        inputNorm=r.take(d); qn=r.take(128); kn=r.take(128);
        qkv.read(r,4096,d);
        output.read(r,d,D);
        postNorm=r.take(d);
        gateUp.read(r,6*d,d);
        down.read(r,d,3*d);
    }
    void step(float *x,int pos,const Rotation &rot,Scratch &buf) {
        int d=qkv.blocks*64;
        norm(x,inputNorm,buf.tmp,d);
        qkv.mul(buf.tmp,buf.qkv);
        float *q=buf.qkv, *k=q+D;
        for(int h=0;h<16;h++) rot.apply(q+h*128,qn);
        for(int h=0;h<8;h++) rot.apply(k+h*128,kn);
        // Keep the high water mark for later passages and predictor frames.
        if(cache.size()<size_t(pos+1)*2*KV) cache.resize(size_t(pos+1)*2*KV);
        std::copy_n(k,2*KV,cache.data()+pos*2*KV);
        for(int h=0;h<16;h++) {
            float *query=q+h*128, *y=buf.att+h*128;
            const float *base=cache.data()+(h/2)*128;
            float peak=-1e30f;
            for(int j=0;j<=pos;j++) {
                float dot=0;
                const float *key=base+j*2*KV;
                for(int i=0;i<128;i++) dot+=query[i]*key[i];
                buf.scores[j]=dot*0.08838834765f;
                peak=std::max(peak,buf.scores[j]);
            }
            std::fill_n(y,128,0.f);
            float sum=0;
            for(int j=0;j<=pos;j++) {
                float weight=std::exp(buf.scores[j]-peak);
                sum+=weight;
                const float *value=base+j*2*KV+KV;
                for(int i=0;i<128;i++) y[i]+=weight*value[i];
            }
            for(int i=0;i<128;i++) y[i]/=sum;
        }
        output.mul(buf.att,buf.tmp);
        for(int i=0;i<d;i++) x[i]+=buf.tmp[i];
        norm(x,postNorm,buf.tmp,d);
        gateUp.mul(buf.tmp,buf.mlp);
        for(int i=0;i<3*d;i++) {
            float gate=buf.mlp[i];
            buf.mlp[i]=gate*buf.mlp[3*d+i]/(1.f+std::exp(-gate));
        }
        down.mul(buf.mlp,buf.tmp);
        for(int i=0;i<d;i++) x[i]+=buf.tmp[i];
    }
};
template<int width,int depth> struct Transformer {
    Layer layers[depth];
    const Half *last;
    void read(Reader &r) {
        for(auto &layer:layers) layer.read(r,width);
        last=r.take(width);
    }
    void step(float *x,int pos,Scratch &buf) {
        Rotation rot(pos);
        for(auto &layer:layers) layer.step(x,pos,rot,buf);
        norm(x,last,x,width);
    }
};
struct Linear {
    Matrix mat;
    const Half *bias;
    void read(Reader &r,int n) {
        mat.read(r,n,D);
        bias=r.take(n);
    }
    void apply(const float *x,float *y) const {
        mat.mul(x,y);
        for(int i=0;i<mat.rows;i++) y[i]+=bias[i];
    }
};
struct Qwen {
    const Half *file;
    size_t bytes;
    Matrix words,codes,books[15];
    Transformer<D,28> talker;
    Transformer<1024,5> predictor;
    Linear fc1,fc2,projection;
    Matrix head,heads[15];
    Scratch buf;
    std::mt19937 rng;
    int pos=0;
    bool seen[2048];
    float hidden[D],pad[D],logits[3072];
    bool load(const Half *p,int bits,size_t length) {
        bytes=length;
        file=p;
        Reader r{p,bits};
        talker.read(r); predictor.read(r);
        fc1.read(r,D); fc2.read(r,D); projection.read(r,1024);
        words.read(r,151936,D); codes.read(r,3072,D);
        head.read(r,3072,D);
        for(int i=0;i<15;i++) {
            books[i].read(r,2048,D);
            heads[i].read(r,2048,1024);
        }
        if(r.cursor!=p+bytes/2) return false;
        text(151671,pad);
        return true;
    }
    void text(int id,float *out) {
        float a[D],b[D];
        words.embedding(id,a);
        fc1.apply(a,b);
        for(float &v:b) v/=1.f+std::exp(-v);
        fc2.apply(b,out);
    }
    int sample(bool first) {
        int ids[2049];
        for(int i=0;i<2048;i++) {
            ids[i]=i;
            if(first && seen[i]) logits[i]*=logits[i]<0 ? 1.05f : 1.f/1.05f;
        }
        ids[2048]=2150;
        std::partial_sort(ids,ids+50,ids+(first?2049:2048),
                          [&](int a,int b){return logits[a]>logits[b];});
        float weights[50];
        for(int i=0;i<50;i++) weights[i]=std::exp((logits[ids[i]]-logits[ids[0]])/.9f);
        return ids[std::discrete_distribution<int>(weights,weights+50)(rng)];
    }
    int next(int32_t *frame) {
        if(!pos || pos>=limit) return -1;
        head.mul(hidden,logits);
        int id=sample(true);
        if(id==2150) return 0;
        frame[0]=id;
        seen[id]=true;
        float small[1024], input[D];
        projection.apply(hidden,small);
        predictor.step(small,0,buf);
        codes.embedding(id,input);
        std::copy_n(pad,D,hidden);
        for(int group=0;group<15;group++) {
            for(int i=0;i<D;i++) hidden[i]+=input[i];
            projection.apply(input,small);
            predictor.step(small,group+1,buf);
            heads[group].mul(small,logits);
            id=sample(false);
            frame[group+1]=id;
            books[group].embedding(id,input);
        }
        for(int i=0;i<D;i++) hidden[i]+=input[i];
        talker.step(hidden,pos++,buf);
        return 1;
    }
    ~Qwen() { munmap((void *)file,bytes); }
};
}
void *qwen_open(const char *path,int bits) {
    if(bits!=4 && bits!=8) return nullptr;
    const size_t bytes=bits==4 ? 1078333952ULL : 1976709632ULL;
    int fd=open(path,O_RDONLY);
    if(fd<0) return nullptr;
    struct stat st;
    void *p=MAP_FAILED;
    if(!fstat(fd,&st) && st.st_size==bytes) p=mmap(nullptr,bytes,PROT_READ,MAP_PRIVATE,fd,0);
    close(fd);
    if(p==MAP_FAILED) return nullptr;
    auto *m=new Qwen;
    if(!m->load((const Half *)p,bits,bytes)) {delete m;return nullptr;}
    return m;
}
void qwen_close(void *h) {delete static_cast<Qwen *>(h);}
int qwen_reset(void *h,int prefix) {
    auto &m=*static_cast<Qwen *>(h);
    if(prefix<0 || prefix>m.pos) return -1;
    m.pos=prefix;
    m.rng.seed(42);
    std::fill_n(m.seen,2048,false);
    return 0;
}
int qwen_feed(void *h,int text,int codec) {
    auto &m=*static_cast<Qwen *>(h);
    if(text<0 || text>=151936 || codec < -1 || codec>=3072 || m.pos>=limit) return -1;
    if(text==151671) std::copy_n(m.pad,D,m.hidden);
    else m.text(text,m.hidden);
    if(codec>=0) {
        m.codes.embedding(codec,m.buf.tmp);
        for(int i=0;i<D;i++) m.hidden[i]+=m.buf.tmp[i];
    }
    m.talker.step(m.hidden,m.pos++,m.buf);
    return 0;
}
int qwen_next(void *h,int32_t *frame) {return static_cast<Qwen *>(h)->next(frame);}
