"""正解の動きが分かるテスト動画を作る (1～2 分、約 200MB): python gen.py 出力フォルダ"""
import os, sys; os.makedirs(os.path.join(sys.argv[1],"mock/cache"),exist_ok=True); os.chdir(sys.argv[1])
import numpy as np, subprocess, json
rng=np.random.default_rng(3); W,H,N=1920,1080,90
def tex(w,h,seed):
    r=np.random.default_rng(seed); o=np.zeros((h,w))
    from PIL import Image
    for c,a in ((60,.35),(20,.3),(7,.35)):
        n=r.random((h//c+3,w//c+3)); o+=a*np.asarray(Image.fromarray(n.astype('f')).resize((w,h),3))
    return np.clip((o-.5)*1.6+.5,0,1)
bg=np.stack([tex(2600,1600,i)*k for i,k in ((1,.5),(1,.6),(2,.7))],-1)
po=np.stack([tex(800,500,i) for i in (5,6,5)],-1)*.9+.1; po[:12]=po[-12:]=1; po[:,:12]=po[:,-12:]=1
def samp(im,x,y):
    h,w=im.shape[:2]; x=np.clip(x,0,w-1.001); y=np.clip(y,0,h-1.001); i=x.astype(int); j=y.astype(int); u=(x-i)[...,None]; v=(y-j)[...,None]
    return (im[j,i]*(1-u)+im[j,i+1]*u)*(1-v)+(im[j+1,i]*(1-u)+im[j+1,i+1]*u)*v
def hom(src,dst):
    A=[];b=[]
    for (x,y),(u,v) in zip(src,dst): A+=[[x,y,1,0,0,0,-u*x,-u*y],[0,0,0,x,y,1,-v*x,-v*y]]; b+=[u,v]
    return np.append(np.linalg.solve(np.array(A,float),np.array(b,float)),1).reshape(3,3)
yy,xx=np.mgrid[0:H,0:W].astype(float); xx+=.5; yy+=.5
p=subprocess.Popen(f"ffmpeg -v error -y -f rawvideo -pix_fmt rgb24 -s {W}x{H} -r 30 -i - -c:v libx264 -crf 12 -pix_fmt yuv420p -g 30 test.mp4".split(),stdin=subprocess.PIPE)
truth=[]
for f in range(N):
    a=np.radians(f*.35); s=1+.003*f; c=np.array([700+f*5.5+12*np.sin(f*.8),480+f*1.5+9*np.sin(f*1.1)])
    q=np.array([[-300,-190],[300,-190],[300,190],[-300,190]],float); q[1:3,1]*=1-.002*f
    R=np.array([[np.cos(a),-np.sin(a)],[np.sin(a),np.cos(a)]]); q=(q@R.T)*s+c
    im=samp(bg,xx+100+f*2.2,yy+100+f*1.3)
    Hi=np.linalg.inv(hom(q,[[0,0],[800,0],[800,500],[0,500]])); M=np.linalg.inv(Hi)
    d=M[2,0]*xx+M[2,1]*yy+M[2,2]; u=(M[0,0]*xx+M[0,1]*yy+M[0,2])/d; v=(M[1,0]*xx+M[1,1]*yy+M[1,2])/d
    m=np.clip(np.minimum(np.minimum(u,800-u),np.minimum(v,500-v))+.5,0,1)[...,None]
    im=im*(1-m)+samp(po,u-.5,v-.5)*m
    p.stdin.write((np.clip(im+rng.normal(0,.012,im.shape),0,1)*255+.5).astype('u1').tobytes()); truth.append((q-[W/2,H/2]).tolist())
p.stdin.close(); p.wait(); json.dump(truth,open('truth.json','w')); print(truth[0],truth[89])

subprocess.run("ffmpeg -v error -y -i test.mp4 -vf format=gray -f rawvideo gray.raw".split(),check=True)
