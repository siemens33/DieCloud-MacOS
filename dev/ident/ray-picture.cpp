// Deterministic perspective ray caster: signed-distance solid, true displaced
// front relief, physically inspired metallic environment specular + softboxes.
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <vector>
#include <fstream>
#include <omp.h>
using std::max;using std::min;
struct V{
 float x,y,z;
 V operator+(V a)const{return{x+a.x,y+a.y,z+a.z};}
 V operator-(V a)const{return{x-a.x,y-a.y,z-a.z};}
 V operator*(float a)const{return{x*a,y*a,z*a};}
};
float dot(V a,V b){return a.x*b.x+a.y*b.y+a.z*b.z;}
float len(V a){return sqrtf(dot(a,a));}
V unit(V a){return a*(1.f/max(.00001f,len(a)));}
float clamp(float x,float a=0,float b=1){return max(a,min(b,x));}
float smooth(float x){x=clamp(x);return x*x*(3-2*x);}
float radians(float a){return a*.017453292519943295f;}
V rx(V a,float ang){float s=sinf(ang),c=cosf(ang);return{a.x,c*a.y-s*a.z,s*a.y+c*a.z};}
V ry(V a,float ang){float s=sinf(ang),c=cosf(ang);return{c*a.x+s*a.z,a.y,-s*a.x+c*a.z};}
V rz(V a,float ang){float s=sinf(ang),c=cosf(ang);return{c*a.x-s*a.y,s*a.x+c*a.y,a.z};}
float mix(float a,float b,float t){return a+(b-a)*t;}
V mixv(V a,V b,float t){return a+(b-a)*t;}
std::vector<unsigned char> tex(1024*1024*3);
std::vector<float> elev(1024*1024);
static constexpr float FACE=.12f, HALFS=.99f, BEVEL=.049f, CORNER=.34f;
float px(float x){return x*450/HALFS + 512;}
float py(float y){return -y*450/HALFS + 512;}
float heightAt(float x,float y){
 float u=px(x),v=py(y);
 if(u<1||v<1||u>=1022||v>=1022)return 0;
 int i=int(u),j=int(v);float a=u-i,b=v-j;
 return mix(mix(elev[j*1024+i],elev[j*1024+i+1],a),mix(elev[(j+1)*1024+i],elev[(j+1)*1024+i+1],a),b);
}
V texAt(float x,float y){
 float u=clamp(px(x),0,1022),v=clamp(py(y),0,1022);
 int i=int(u),j=int(v);float a=u-i,b=v-j; V c={0,0,0};float* q=&c.x;
 for(int k=0;k<3;k++){
   float val=mix(mix(tex[(j*1024+i)*3+k],tex[(j*1024+i+1)*3+k],a),mix(tex[((j+1)*1024+i)*3+k],tex[((j+1)*1024+i+1)*3+k],a),b)/255.f;
   q[k]=val*val;
 }return c;
}
float xyDist(float x,float y) {
 float qx=fabsf(x)-(HALFS-CORNER),qy=fabsf(y)-(HALFS-CORNER);
 float ax=max(qx,0.f),ay=max(qy,0.f);
 return sqrtf(ax*ax+ay*ay)+min(max(qx,qy),0.f)-(CORNER-BEVEL);
}
float sdf(V p){
 float d=xyDist(p.x,p.y),q=fabsf(p.z)-(FACE-BEVEL);
 if(p.z>0&&d<-.02f)q-=heightAt(p.x,p.y);
 float dx=max(d,0.f),dz=max(q,0.f);
 return sqrtf(dx*dx+dz*dz)+min(max(d,q),0.f)-BEVEL;
}
struct Pose {
 float yaw,pitch,roll,dist,centerY,centerX,t;
 V world(V a)const{return rz(ry(rx(a,pitch),yaw),roll);}
 V local(V a)const{return rx(ry(rz(a,-roll),-yaw),-pitch);}
};
Pose pose(float t){
 // Linger on a three-quarter macro angle, orbit lightly past straight-on,
 // then let the finished product settle at the centre.
 float first=smooth(t/1.94f), second=smooth((t-1.94f)/1.62f);
 float yaw=mix(-44.f,22.f,first);yaw=mix(yaw,-2.5f,second);
 float pitch=mix(9.f,-7.f,first);pitch=mix(pitch,1.2f,second);
 float roll=mix(-8.f,5.f,first);roll=mix(roll,0.f,second);
 float dist=mix(3.49f,4.55f,smooth(t/3.3f));
 float cy=mix(.0f,.33f,smooth((t-1.93f)/1.18f));
 float cx=mix(-.11f,0.f,smooth(t/3.4f));
 return{radians(yaw),radians(pitch),radians(roll),dist,cy,cx,t};
}
bool intersect(V o,V r,V& p){
 // Compact ray interval: bounding sphere, then sphere-trace actual relief.
 float b=dot(o,r),c=dot(o,o)-1.44f*1.44f;
 float disc=b*b-c; if(disc<0)return false;float sq=sqrtf(disc);
 float t=max(0.f,-b-sq),end=-b+sq;
 // Early slab clipping avoids long marches for rays crossing the empty background.
 for(int i=0;i<3;i++){
   float a=(&o.x)[i],v=(&r.x)[i],bound=i==2?.18f:1.002f;
   if(fabsf(v)<1e-6f){if(fabsf(a)>bound)return false;continue;}
   float l=(-bound-a)/v,h=(bound-a)/v;if(l>h)std::swap(l,h);
   t=max(t,l);end=min(end,h);
 }
 for(int i=0;i<55&&t<=end;i++){
   p=o+r*t;float d=sdf(p);
   if(d<.00075f)return true;
   t+=max(.00055f,d*.77f);
 }
 return false;
}
V normal(V p){
 float d=.0022f;return unit({sdf(p+V{d,0,0})-sdf(p-V{d,0,0}),sdf(p+V{0,d,0})-sdf(p-V{0,d,0}),sdf(p+V{0,0,d})-sdf(p-V{0,0,d})});
}
// Reflection lobes from broad studio strip boxes; orientation independent of camera.
float lobe(V r,V dir,float sharp){return powf(max(0.f,dot(r,unit(dir))),sharp);}
V background(float u,float v,float t){
 // Subtle cool halo behind the solid; arc of soft illumination below, not a second logo.
 float rad=(u*u*.82f+(v-.10f)*(v-.10f)*1.5f);
 float slow=.02f*sinf(t*1.45f);
 float halo=expf(-rad*2.7f);
 float horizontal=expf(-powf((v+.55f-.04f*sinf(t*.8f))*8.f,2.f))*expf(-u*u*1.55f);
 float sweepTime=expf(-powf((t-2.10f)/.46f,2.f));
 float backlight=expf(-powf((u+.32f)*1.6f,2.f)-powf((v-.12f+.20f*u)*2.5f,2.f))*sweepTime;
 float beam=expf(-powf((v-.31f*u+.04f*cosf(t*.8f))*13.f,2.f))*expf(-rad*1.8f)*(.17f+.83f*expf(-powf((t-1.2f)*.65f,2.f)));
 float shade=max(0.f,1.f-sqrtf(rad)*.36f);
 return {(.0047f+.027f*halo+.011f*horizontal+.005f*beam+.018f*backlight)*shade,
         (.0062f+.035f*halo+.015f*horizontal+.009f*beam+.027f*backlight)*shade,
         (.0094f+.053f*halo+.022f*horizontal+.016f*beam+.043f*backlight)*shade};
}
V lighting(V p,V n,V ray,Pose P){
 const V N=P.world(n),Vw=P.world(ray)*(-1);
 const V R=N*(2*dot(N,Vw))-Vw;
 float t=P.t, localHeight=heightAt(p.x,p.y);
 V base=texAt(p.x,p.y);
 // Charcoal anodized back and true thickness; a machined silver seam along the front lip.
 float lip=smooth((p.z-.042f)/.035f)*(1-smooth((p.z-.092f)/.028f));
 float flat=smooth((n.z-.10f)/.48f)*smooth((p.z+.025f)/.10f);
 float edge=1-flat;
 V side=mixv({.009f,.011f,.016f},{.16f,.18f,.21f},lip*.72f);
 base=mixv(side,base,flat);
 // A beveled displacement along the original silver marks is actually shaded
 // by studio illumination, producing moving edge highlights during the orbit.
 float raised=smooth(localHeight/.014f);
 float rim=smooth((xyDist(p.x,p.y)+.075f)/.06f)*smooth((p.z-.033f)/.08f);
 float lightness=max(base.x,max(base.y,base.z));
 float metal=clamp(.24f+raised*.51f+rim*.36f+lip*.22f+smooth((lightness-.05f)/.20f)*.24f);
 V key=unit({-.58f,.78f,.52f}),fill=unit({.7f,.28f,.56f}),back=unit({.1f,-.5f,-.78f});
 float diffuse=.20f+.70f*max(0.f,dot(N,key))+.24f*max(0.f,dot(N,fill))+.08f*max(0.f,dot(N,back));
 V moving=unit({mix(-1.4f,1.15f,smooth(t/3.42f)),.44f,.98f});
 float sweep=lobe(R,moving,19.f);
 float strip=lobe(R,{-.8f,.55f,.42f},14.f),lower=lobe(R,{.1f,-.90f,.44f},26.f);
 float soft=lobe(R,{.31f,.70f,.75f},7.f);
 float rimlight=lobe(R,{.72f,.06f,-.57f},10.f);
 // Strong side/raised rim glances and muted reflection in the graphite face.
 float spec=(.48f*strip+.76f*sweep+.11f*soft+.17f*lower+.62f*rimlight)*metal;
 float fresnel=powf(clamp(1-dot(N,Vw)),4.f);
 spec+=fresnel*(.028f+metal*.10f+edge*.06f);
 V result=base*(.72f+diffuse*.66f)+V{.83f,.89f,1.f}*(spec*(.38f+.62f*max(raised,max(edge,rim))));
 // At the musical accent, a narrow strip softbox pans across the real
 // raised lettering. The finite-width light moves across the surface and
 // responds to the relief normal, while the textured graphite stays subdued.
 float cue=expf(-powf((t-2.13f)/.43f,2.f));
 float stripeCenter=mix(-1.3f,1.3f,clamp((t-1.72f)/.83f));
 float stripe=expf(-powf((p.x+.37f*p.y-stripeCenter)/.22f,2.f))*cue*flat;
 float shapeGlint=raised*(.65f+.35f*max(0.f,dot(N,unit({-.35f,.48f,.78f}))));
 float silverGlint=shapeGlint*.38f+rim*.27f;
 result=result+V{1.f,.96f,.89f}*(stripe*(.016f+silverGlint));
 float grazing=powf(clamp(1-dot(N,Vw)),2.4f);
 result=result+V{.47f,.60f,.84f}*(grazing*lip*.16f);
 return result;
}
unsigned char encode(float x,float grain){
 // Filmic shoulder on metal glints, protect near-black graphite.
 x=max(0.f,x);
 float y=sqrtf(x/(1+.40f*x));
 return (unsigned char)(clamp(y+grain)*255.f+.5f);
}
V render(float sx,float sy,Pose P){
 constexpr float focal=1.98f;
 V worldRay=unit({sx/focal,sy/focal,-1});
 V o=P.local({-P.centerX,-P.centerY,P.dist}),r=P.local(worldRay);
 V p;
 if(!intersect(o,r,p))return background(sx,sy,P.t);
 V n=normal(p);return lighting(p,n,r,P);
}
int main(int argc,char** argv){
 if(argc<7)return 1;
 std::ifstream fr(argv[1],std::ios::binary),fz(argv[2],std::ios::binary);
 fr.read((char*)tex.data(),tex.size());fz.read((char*)elev.data(),elev.size()*sizeof(float));
 if(!fr||!fz)return 2;
 int w=atoi(argv[3]),h=atoi(argv[4]);omp_set_num_threads(atoi(argv[5]));
 std::vector<unsigned char> data(w*h*3);
 for(int arg=6;arg<argc;arg++){
   int frame=atoi(argv[arg]);Pose P=pose((frame+.5f)/30.f);
   #pragma omp parallel for schedule(dynamic,8)
   for(int j=0;j<h;j++)for(int i=0;i<w;i++){
     float u=(2*(i+.5f)-w)/h,v=(h-2*(j+.5f))/h;
     V c=render(u,v,P);
     // Four additional subpixel rays only at silhouette discontinuities, where
     // sharpening would reveal jaggies. Interior bevels are smoothly sampled.
     V left=render(u-.65f/h,v,P),right=render(u+.65f/h,v,P);
     V delta=left-right;
     if(dot(delta,delta)>.0022f){
       V top=render(u,v+.65f/h,P),bottom=render(u,v-.65f/h,P);
       c=(c+left+right+top+bottom)*.2f;
     }else c=(c*2+left+right)*.25f;
     unsigned int hash=(i*1973u+j*9277u+89173u);hash^=hash<<13;hash^=hash>>17;hash^=hash<<5;
     float grain=((hash&255)/255.f-.5f)*.007f;
     int n=(j*w+i)*3;
     data[n]=encode(c.x,grain);data[n+1]=encode(c.y,grain);data[n+2]=encode(c.z,grain);
   }
   if(fwrite(data.data(),1,data.size(),stdout)!=data.size())return 3;
   fflush(stdout);
 }
}
