#include <metal_stdlib>
using namespace metal;

struct Frame {
    float4 screen;  // width, height, seconds, rotor phase
    float4 view;    // turn, pitch, separation, scene
    float4 load;    // fan, temperature, power, gpu
    float4 memory;  // resident, compressed, traffic in/out
    float4 options; // CPU/GPU peaks in °C, shutter blur, air displacement
    float4 tint;
    float4 cores[16];
    float4 banks;  // reserved, reserved, CPU clusters, GPU groups
    float4 motion; // tiler, renderer, swap allocation fraction, busiest core
    float4 flow;   // page flow in/out, meter zoom and caption
    float4 group[8]; // first core, count, type or mask, mean load
};
constant float tau = 6.28318530718;
constant float3 ice = float3(.57,.86,1.);
constant float3 steel = float3(.77,.84,.92);
constant float3 ink = float3(.019,.03,.052);

vertex float4 cover(uint i [[vertex_id]]) {
    return float4(float2((i<<1)&2,i&2)*2.-1.,0.,1.);
}

float2 rot(float2 p,float a) {
    float s=sin(a), c=cos(a);
    return float2(c*p.x-s*p.y,s*p.x+c*p.y);
}
float noise(float2 p) {
    float3 q=fract(float3(p.xyx)*float3(.1031,.11369,.13787));
    q+=dot(q,q.yzx+19.19);
    return fract((q.x+q.y)*q.z);
}
float gauss(float p,float w) { float k=p/w; return exp(-k*k); }
float line(float p,float w,float aa) {return 1.-smoothstep(w-aa,w+aa,abs(p));}
float box(float2 p,float2 b,float r) {
    float2 d = abs(p) - b + r;
    return length(max(d,0.)) + min(max(d.x,d.y),0.) - r;
}
float wave(float v) {return .5+.5*cos(v);}
float film(float a) {
    // Wide studio strips, narrow highlights and reflected floor.
    float x = cos(a+1.04), y = sin(a-.8);
    return .06 + .52*pow(max(x,0.),6.) + .42*pow(max(-x,0.),18.)
        + .51*gauss(y-.24,.12)+.55*gauss(x-.66,.048)+.1*wave(5.*a);
}
float3 alloy(float a, float u, float grain) {
    float3 base = mix(float3(.54,.6,.71),float3(.96,.945,.914),wave(a+1.2));
    float f=film(a+u*.65);
    return base*(.15+f*.69+.08*grain+.38*gauss(u-.08,.045)+.35*gauss(u-.91,.034))
        + .22*ice*gauss(cos(a+u*.38)-.22,.085);
}
struct Ray {
    float2 mid, slope; float zoom;
    float2 at(float z) const thread { return mid + slope*z; }
};
Ray orbit(float2 p,float az,float pitch,float size) {
    // Intersect orthographic eye rays with planes in the local coordinate system.
    return Ray{rot(float2(p.x,p.y/cos(pitch)),-az)/size,
               rot(float2(0.,-tan(pitch)),-az),size};
}
struct Surface {
    float3 c;
    float alpha;
    void paint(float3 light, float v) thread {
        v=saturate(v); c=mix(c,light,v); alpha=mix(alpha,1.,v);
    }
};
float3 screw(float2 p, float seed) {
    p=rot(p,seed);
    float a=atan2(p.y,p.x), r=length(p);
    float3 c=alloy(a,r,0.) * (.29+.48*gauss(r-.76,.18));
    c*=smoothstep(.46+.066*cos(a*6.),.51+.066*cos(a*6.),r);
    return c*(1.-smoothstep(.76,1.,r));
}
float3 vent(float2 p, float r, float a) {
    float2 grid=p*54.;
    grid.x+=.5*fmod(floor(grid.y),2.);
    float d=length(fract(grid)-.5);
    return (ink + steel*.12*smoothstep(.28,.39,d))*(.6+.4*film(a)) + ice*.035*wave(245.*r);
}
float3 lamella(float air, float r, float a, float phase, float3 tint, float blur, float aa) {
    // Swept impeller. Pitch changes across the chord, stronger leading-edge bevel.
    float t=saturate((r-.315)/.493);
    float theta=a-phase - .55*t*t + .13*t;
    float blade=theta*(27./tau);
    float w=fract(blade);
    float sharp=max(aa*3.8/max(.2,r),.013);
    float foil=smoothstep(0.,sharp,w)*(1.-smoothstep(.79-sharp,.79,w));
    float s=w/.79;
    float world=a+.8*t+.32*s;
    float n=film(world+1.22*s);
    float light=.26+.55*n+.17*cos(2.*world)+.105*t;
    float3 graphite = mix(float3(.17,.195,.235),float3(.56,.61,.69),.24+.75*s);
    float3 surface=graphite*light*(.62+.38*sqrt(saturate(s))) +
        (.45+.55*film(a-.56))*steel*(.45*gauss(w-.745,.023)+.18*gauss(w-.052,.023));
    surface+=tint*(.15+.4*wave(a-.8))*(.08+gauss(s-.91,.2)*.48)*smoothstep(.35,1.,t);
    surface+=float3(.96,.84,.63)*gauss(world-2.0,.48)*(.17+.14*gauss(s-.32,.1));
    float3 back=ink*.73+tint*(.05+.25*pow(t,6.))*(.6+.32*cos(4.*a));
    float3 result=mix(back,surface,foil);
    float3 streak=steel*(.083+.19*film(a+1.12*t)) + tint*.11*t
        + steel*.022*sin(510.*r+sin(theta*7.));
    result=mix(result,streak,blur);
    // An asymmetric set of brushed blade tips remains distinguishable between frames.
    float sector=atan2(sin(theta),cos(theta));
    float sweep=gauss(sector+.40,.65)*smoothstep(.08,.92,t);
    result+=tint*(.035+.36*blur)*sweep*(.55+.45*foil);
    result+=ice*(.04+.44*blur)*gauss(sector,.18)*gauss(t-.85,.14);
    float trail=smoothstep(-1.37,-.03,sector)*(1.-smoothstep(-.03,.10,sector));
    result+=ice*blur*trail*gauss(t-.885,.027);
    // Advection is integrated separately from rotor phase, so a repeating blade
    // pattern cannot freeze all motion at integral rotations per display frame.
    float phi=(a-.46*t*t)*9./tau;
    float wind=gauss(fract(phi+.5)-.5,.044);
    float pulse=gauss(fract(t*.87-air+noise(float2(floor(phi+.5),17.)))-.5,.118);
    result+=ice*.52*blur*wind*pulse;
    return result*(.24+.76*smoothstep(.312,.395,r))*(1.-.62*smoothstep(.74,.819,r));
}
float3 cap(float2 p, float r, float a, float phase, float3 tint, float aa) {
    float grain=noise(floor(float2(r*1150.,0.)));
    float3 c = alloy(a,r*.46,grain)*(.76+.12*cos(640.*r));
    c+=.17*steel*gauss(r-.28,.005);
    c*=.97-.41*gauss(r-.307,.005);
    if(r<.242) {
        float3 graphite=ink*1.65 + .19*steel*film(a+.9*r) + .025*grain;
        graphite+=ice*.24*gauss(r-.23,.0028);
        float3 center=ink+.1*steel*wave(a+1.)+.06*tint;
        c=mix(center,graphite,smoothstep(.186,.19,r));
        c+=alloy(a,.06,grain)*.68*line(r-.188,.0028,aa);
        // Three swept cut-outs in a floating ceramic badge.
        float u=fract((a-phase-.7*smoothstep(.028,.123,r))*3./tau);
        float k=sin(3.14159*saturate((r-.019)/.11));
        float mark = smoothstep(.012,.028,r)*(1.-smoothstep(.118,.129,r))
            *line(u-.5,.282*sqrt(max(0.,k)),aa*5.);
        float3 enamel=mix(steel,tint,smoothstep(.30,.78,cos(a-phase-1.46)));
        c=mix(c,enamel*(1.08+.09*cos(a+1.6)),mark);
        float markAngle=atan2(sin(a-phase),cos(a-phase));
        c+=tint*.89*gauss(markAngle,.293)*gauss(r-.211,.012);
        c+=ice*.72*gauss(markAngle,.097)*gauss(r-.211,.008);
        c+=.34*ice*line(r-.177,.0012,aa)*film(a-.66);
    }
    c=mix(c,ink,line(r-.248,.0034,aa));
    c+=tint*(.94*line(r-.254,.0024,aa)+.23*gauss(r-.255,.009));
    if(r>.31) c=ink+steel*.14*film(a)+steel*gauss(r-.323,.003)*.5;
    return c;
}

void fan(thread Surface &f, float2 uv, constant Frame &u, float aa) {
    float split=u.view.z, pitch=u.view.y, az=u.view.x;
    float3 tint=u.tint.rgb;
    // Look around the complete stack. A horizontal drag changes the normal
    // and the parallax between layers, independently of the impeller phase.
    float zoom=1.-.10*split;
    float2 mid=float2(uv.x/cos(az)+tan(az)*tan(pitch)*uv.y,uv.y/cos(pitch));
    float2 slope=float2(-tan(az)/cos(pitch),-tan(pitch));
    Ray ray={rot(mid,.11)/zoom,rot(slope,.11),zoom};
    float floorZ=-.092-.49*split, rotorZ=.018, topZ=.087+.50*split;
    float2 p=ray.at(floorZ-.08);
    float r=length(p), a=atan2(p.y,p.x);
    float3 side=alloy(a,r*1.5,0.)*.36+ink;
    float rb=length(ray.at(floorZ));
    float facing=step(rb,r);
    f.paint(side*(.48+.35*facing)+.08*tint*gauss(r-.99,.009),1.-smoothstep(.992,.998,r));
    p=ray.at(floorZ); r=length(p); a=atan2(p.y,p.x);
    if(r<1.006) {
        float3 base=vent(p,r,a);
        base=mix(base,.52*alloy(a,(r-.926)*16.,0.),smoothstep(.912,.92,r));
        base+=tint*(.24*gauss(r-.8,.055)+.75*gauss(r-.88,.006));
        float cuts=abs(fract(a*96./tau)-.5);
        if(r>.66 && r<.855) base*=.16+.84*smoothstep(.19,.29,cuts);
        if(r<.344) base=ink+.48*alloy(a,r,noise(p))*smoothstep(.31,.34,r)+tint*.31*gauss(r-.276,.006);
        if(r<.205) base=.55*alloy(a,5.*r,noise(p))+.21*tint*gauss(r-.196,.011);
        base*=.35+.65*smoothstep(.60,.968,length(ray.at(rotorZ)));
        f.paint(base,1.-smoothstep(.991,.996,r));
    }
    float phase=u.screen.w;
    // Lower lip of impeller and its rotating intake.
    p=ray.at(rotorZ-.052); r=length(p); a=atan2(p.y,p.x);
    f.paint(ink+steel*.12*film(a)+.13*tint*gauss(r-.813,.008),1.-smoothstep(.81,.817,r));
    p=ray.at(rotorZ); r=length(p); a=atan2(p.y,p.x);
    if (r<.825) {
        float3 c=lamella(u.options.w,r,a,phase,tint,u.options.z,aa);
        c+=steel*.29*line(r-.814,.003,aa);
        f.paint(c,1.-smoothstep(.815-aa,.815+aa,r));
    }
    p=ray.at(rotorZ+.022);r=length(p);a=atan2(p.y,p.x);
    f.paint(ink+steel*.081*film(a),1.-smoothstep(.326,.346,r));
    p=ray.at(rotorZ+.05);r=length(p);a=atan2(p.y,p.x);
    if(r<.335) f.paint(cap(p,r,a,phase,tint,aa),1.-smoothstep(.327-aa,.327+aa,r));
    // Machined collar under the glass and a ring of engraved radial divisions.
    p=ray.at(topZ-.038); r=length(p); a=atan2(p.y,p.x);
    f.paint(ink+steel*.16*film(a),line(r-.897,.097,aa));
    p=ray.at(topZ);r=length(p);a=atan2(p.y,p.x);
    if (r>.789 && r<1.025) {
        float t=(r-.805)/.195;
        float3 c=alloy(a+az,t,noise(floor(p*470.)))*(.42+.43*gauss(t-.065,.085));
        c+=tint*(.16*gauss(r-.827,.028)+.91*line(r-.824,.0035,aa));
        if (r>.845 && r<.965) {
            c=ink*1.95+steel*.088*film(a+az)+noise(floor(p*480.))*.025;
            float divisions=(atan2(p.x,p.y)/tau+.5)*144.;
            float tick=abs(fract(divisions+.5)-.5);
            float major=step(abs(fract(divisions/6.+.5)-.5),.065);
            float l=.019+.024*major;
            c+=steel*(.42+.36*major)*line(r-.867-l*.5,l*.5,aa)*line(tick,.047+.012*major,aa*22.);
            float meter=fract(atan2(p.x,p.y)/tau+1.);
            c+=tint*(.13+.9*step(meter,u.load.x))*(line(r-.93,.005,aa)+.17*gauss(r-.93,.021));
            float2 bolt=rot(float2(r,0.),(fract(a*4./tau)-.5)*tau/4.)-float2(.911,0.);
            if (length(bolt)<.036) c=mix(c,screw(bolt/.036,a*1.42),(1.-smoothstep(.033,.036,length(bolt))));
        }
        c+=steel*.26*gauss(r-.973,.0025);
        c*=1.-.39*gauss(r-.983,.002);
        f.paint(c,line(r-.900,.0975,aa));
    }
    // Refractive edge, polished bevel and two soft boxes reflected in the cover.
    p=ray.at(topZ+.014);r=length(p);a=atan2(p.y,p.x)+az;
    if(r<1.02) {
        float3 reflection=steel*(.34*gauss(cos(a+.85)+r*.25,.37)+.33*gauss(cos(a+.76)-r*.54,.15));
        float bevel=gauss(r-.999,.009);
        float3 glass=tint*.15+ice*.25+reflection;
        float band=gauss(p.x+.47*p.y+.28*cos(az)-.28*pitch,.152);
        float3 c=f.c+reflection*(.046+.22*r*r)+bevel*glass*.51+ice*band*(.067+split*.18);
        c+=steel*(.42+.65*film(a))*line(r-1.001,.0025,aa);
        c+=tint*(.16+.8*film(a+1.))*gauss(r-.803,.004);
        f.c=mix(f.c,c,1.-smoothstep(1.002,1.009,r));
        f.alpha=max(f.alpha,(.063+.42*bevel+.16*length(reflection)+.19*band)*(1.-smoothstep(1.002,1.009,r)));
    }
}

float3 traces(float2 p,float time,float3 tint, float activity) {
    float2 q=abs(p);
    if(q.y>q.x) q=q.yx;
    float route=(q.y+max(0.,q.x-.51)*.52)*54.;
    float lane=floor(route);
    float seed=noise(float2(lane,42.));
    float k=fract(route)-.5;
    float active=step(seed,.1+.9*activity);
    float impulse=gauss(fract(4.*q.x+seed-time*(.27+seed*.8))-.5,.11)*active;
    float3 c=ink+.11*steel*noise(floor(p*280.));
    c+=(float3(.51,.32,.19)*(.42+.58*seed)+tint*impulse)*line(k,.067,.075);
    c+=tint*.18*impulse;
    float dotPad=length(float2(k,(q.x-.77-.13*seed)*54.));
    c+=float3(1.,.8,.53)*.63*line(dotPad-.24,.095,.05);
    return c;
}
struct Hit { float3 pt; float top; float side; };

// The entry point of an orthographic ray into a box. Local Z is height above the substrate.
Hit intersection(Ray ray, float3 center, float3 halfSize) {
    float2 dir=ray.slope+select(float2(0.),float2(.00001),abs(ray.slope)<.00001);
    float2 x1=(center.xy-halfSize.xy-ray.mid)/dir;
    float2 x2=(center.xy+halfSize.xy-ray.mid)/dir;
    float2 front=max(x1,x2), rear=min(x1,x2);
    float z=min(min(front.x,front.y),center.z+halfSize.z);
    float3 pt=float3(ray.at(z),z)-center;
    float inside=step(max(max(rear.x,rear.y),center.z-halfSize.z),z);
    return Hit{pt,step(center.z+halfSize.z-.0001,z),inside};
}
float3 copper(float v) {
    return mix(float3(.14,.046,.021),float3(1.,.60,.298),saturate(v))
        +float3(1.,.93,.88)*.58*max(0.,v-.75);
}
// The CPU and GPU fields are logical zones. Probe addresses carry no x/y coordinates.
void thermal(thread Surface &f,float2 p,constant Frame &u,float aa) {
    float t=u.screen.z;
    float2 dim=float2(1.09,.883);
    float d=box(p,dim,.126);
    float distanceToEdge=min(dim.x-abs(p.x),dim.y-abs(p.y));
    float trackCoord=dim.x-abs(p.x)<dim.y-abs(p.y)?p.y:p.x;
    float pin=abs(fract(trackCoord*22.+.5)-.5);
    float3 edge=alloy(atan2(p.y,p.x),d*12.,noise(floor(p*440.)));
    float3 substrate=traces(p,t,ice,0.)*.58+ink*.63;
    if(d>aa) return;
    float3 c=substrate;
    c+=copper(.83)*line(d+.015,.005,aa)+.49*edge*line(d+.048,.011,aa);
    float leads=line(pin,.193,aa*7.)*line(distanceToEdge-.117,.052,aa);
    c+=copper(.42+.41*wave(distanceToEdge*86.))*leads;
    float2 corner=abs(p)-dim+.12;
    if(length(corner)<.057) c=screw(corner/.055,.51);
    float rim=box(p,dim-.162,.074);
    if(rim<0.) {
        c=alloy(atan2(p.y,p.x),rim*14.,noise(p))*.63;
        if(rim<-.047) c=ink+.04*steel;
        c+=ice*.28*gauss(rim+.014,.004);
        c+=copper(.84)*gauss(rim+.043,.005);
    }
    bool cpu=p.x<0.;
    float value=cpu ? u.options.x : u.options.y;
    float3 color=cpu ? u.tint.rgb : u.cores[0].xyz;
    float2 q=p-float2(cpu?-.43:.43,0.);
    float die=box(q,float2(.404,.614),.042);
    // The same maximum drives every pad in a zone. The two halves share one scale.
    if(die<0.) {
        float2 coord=(q/float2(.808,1.228))+.5;
        float2 division=cpu ? float2(5.,3.) : float2(4.,4.);
        float2 tiles=fract(coord*division)-.5;
        float pattern=box(tiles,float2(.447),.044);
        float2 bus=fract(tiles*float2(3.,5.))-.5;
        float etched=gauss(box(bus,float2(.405),.01),.047);
        float intensity=value<0.?0.:.56+.39*saturate((value-25.)/78.);
        float glint=.94+.06*wave(t*1.31+q.y*3.);
        c=ink+.09*color;
        c+=color*(.45+.23*etched+.08*wave(q.x*490.))*intensity*glint*(1.-smoothstep(-.026,.003,pattern));
        c+=(color+.21*ice)*gauss(pattern,.027)*.83*intensity;
        c+=color*.51*gauss(die+.009,.012);
        c+=ice*.11*gauss(q.x+.47*q.y-.27,.043);
        // Reserve an uninterrupted strip for the native temperature type.
        c=mix(c,ink*1.28+.075*color,(1.-smoothstep(.46,.64,u.flow.w))*(1.-smoothstep(.219,.33,abs(q.y))));
        c+=.12*(1.-smoothstep(.46,.64,u.flow.w))*color*gauss(abs(q.y)-.23,.005);
    }
    c+=steel*.41*gauss(p.x,.006)*line(p.y,.57,.025);
    float sheen=.11*gauss(p.x+.48*p.y+.38+.053*sin(t*.45),.14);
    c+=ice*sheen+.23*steel*gauss(rim+.029,.004);
    f.paint(c,1.-smoothstep(-aa,aa,d));
}
float segment(float2 p,float2 a,float2 b) {
    float2 q=p-a,v=b-a;
    return length(q-v*clamp(dot(q,v)/dot(v,v),0.,1.));
}
float digit(float2 p,int n) {
    float a=.58,b=.89;
    float2 tl=float2(-a,b),tr=float2(a,b),ml=float2(-a,0.),mr=float2(a,0.);
    float2 bl=float2(-a,-b),br=float2(a,-b);
    const int patterns[11]={63,6,91,79,102,109,125,7,127,111,64};
    int bits=patterns[clamp(n,0,10)];
    float d=20.;
    if(bits&1) d=min(d,segment(p,tl+.064*float2(1,0),tr-.064*float2(1,0)));
    if(bits&2) d=min(d,segment(p,tr-.079*float2(0,1),mr+.079*float2(0,1)));
    if(bits&4) d=min(d,segment(p,mr-.079*float2(0,1),br+.079*float2(0,1)));
    if(bits&8) d=min(d,segment(p,bl+.064*float2(1,0),br-.064*float2(1,0)));
    if(bits&16) d=min(d,segment(p,ml-.079*float2(0,1),bl+.079*float2(0,1)));
    if(bits&32) d=min(d,segment(p,tl-.079*float2(0,1),ml+.079*float2(0,1)));
    if(bits&64) d=min(d,segment(p,ml+.064*float2(1,0),mr-.064*float2(1,0)));
    return d;
}
// A continuous smoked lens, one emissive layer for the entire watt reading.
void power(thread Surface &f,float2 p,constant Frame &u,float aa) {
    float unfold=u.view.z;
    float2 bounds=float2(1.025,.624);
    float d=box(p,bounds,.187);
    float a=atan2(p.y,p.x);
    float grain=noise(floor(p*440.));
    float3 amber=float3(1.,.306,.033);
    float3 shell=alloy(a,d*4.,grain);
    if(d>aa) return;
    float3 c=shell*.82;
    c+=steel*.49*gauss(d+.006,.005);
    c+=copper(.83)*gauss(d+.061,.006);
    float inner=box(p,bounds-.082,.123);
    if(inner<0.) {
        c=float3(.044,.033,.049)+float3(.084,.027,.006)*gauss(p.y,.41);
        float2 cell=p*float2(56.,41.);
        cell.x+=.5*fmod(floor(cell.y),2.);
        c+=copper(.52)*.147*gauss(length(fract(cell)-.5)-.396,.072);
        float watts=u.load.z*100.;
        int raw=max(0,int(floor(watts*10.+.5)));
        int digits=raw>=10000?5:(raw>=1000?4:(raw>=100?3:2));
        float size=min(.272,1.61/(float(digits)*1.52+1.59));
        float spacing=1.52;
        float2 field=(p-float2(0.,.008))/float2(size,size*1.37);
        float groupWidth=float(digits)*spacing+.31+1.43;
        float start=-groupWidth*.5+spacing*.5;
        float lit=40., off=40.;
        for(int i=0;i<digits;++i) {
            int divisor=1;
            for(int k=0;k<digits-i-1;++k) divisor*=10;
            float x=start+spacing*float(i)+(i==digits-1?.31:0.);
            float2 pos=field-float2(x,0.);
            off=min(off,digit(pos,8));
            lit=min(lit,digit(pos,watts<0.?10:raw/divisor%10));
            if(i==digits-2 && watts>=0.) lit=min(lit,length((pos-float2(.918,-.827))*float2(.75,1.)));
        }
        // The W shares the glass with the digits. Its cap height is about half a numeral.
        float2 q=field-float2(groupWidth*.5-.49,-.475);
        float unit=min(min(segment(q,float2(-.43,.41),float2(-.22,-.41)),
                           segment(q,float2(-.22,-.41),float2(0.,.14))),
                       min(segment(q,float2(0.,.14),float2(.22,-.41)),
                           segment(q,float2(.22,-.41),float2(.43,.41))));
        float unitGlow=gauss(unit,.049);
        c+=float3(1.,.51,.095)*(1.18*unitGlow+.33*gauss(unit,.11));
        c+=steel*.46*gauss(unit,.019);
        c+=copper(.52)*gauss(off,.049)*.34;
        c+=amber*(.19+.21*saturate(watts/85.))*gauss(lit,.55);
        c+=float3(.98,.204,.024)*gauss(lit,.147)*1.1;
        c+=float3(1.,.81,.21)*gauss(lit,.068)*1.42+steel*.75*gauss(lit,.024);
        c+=amber*.21*gauss(p.y+.439,.057)*gauss(p.x,.87);
        float glint=p.x+.49*p.y-.087*sin(u.screen.z*.37);
        c+=ice*(.056*gauss(glint+.55,.216)+.062*gauss(glint-.54,.035));
        c+=steel*(.2*gauss(inner+.014,.009)+.25*gauss(p.y-.495,.013));
        c+=ice*.21*gauss(inner+.036,.004)*film(a+.42);
        float3 panel=ink+.025*steel+amber*(.049+.062*gauss(p.y-.39,.18));
        panel+=ice*.022*gauss(glint+.1,.27)+copper(.39)*.09*gauss(inner+.014,.015);
        c=mix(c,panel,smoothstep(.03,.58,unfold));
        c*=.61+.39*smoothstep(0.,.04,-inner);
    }
    f.paint(c,1.-smoothstep(-aa,aa,d));
}
// The camera stays in front of the face. Test the face and rounded side walls.
struct MeterHit {
    float3 point;
    float3 eye;
    float2 normal;
    bool face;
    bool hit;
};
MeterHit meterHit(float2 uv,float2 angle,float2 bounds,float depth,float2 radius) {
    float2 c=cos(angle),s=sin(angle);
    float3 eye=float3(-s.x,-c.x*s.y,c.x*c.y);
    float3 o=float3(c.x*uv.x,c.y*uv.y-s.x*s.y*uv.x,s.y*uv.y+s.x*c.y*uv.x);
    float3 h=float3(bounds,depth);
    float3 v=select(eye,float3(.000001),abs(eye)<.000001);
    float3 limits=(sign(v)*h-o)/v;
    float3 farLimits=(-sign(v)*h-o)/v;
    float end=min(limits.x,min(limits.y,limits.z));
    float begin=max(farLimits.x,max(farLimits.y,farLimits.z));
    MeterHit hit={float3(0.),eye,float2(0.),false,false};
    if(end<begin) return hit;
    float3 point=o+eye*end;
    float2 center=sign(point.xy)*(bounds-radius);
    float2 q=(point.xy-center)/radius;
    bool face=end==limits.z;
    if(all(abs(point.xy)>bounds-radius) && dot(q,q)>1.) {
        float2 dir=eye.xy/radius;
        float a=dot(dir,dir);
        float b=dot(dir,q);
        float delta=b*b-a*(dot(q,q)-1.);
        // If the curve lies in front of the near plane, the ray misses this corner.
        if(b<=0. || delta<=0. || a<.0000001) return hit;
        end+=(sqrt(delta)-b)/a;
        if(end<begin) return hit;
        point=o+eye*end;
        face=false;
    }
    float2 edge=(point.xy-clamp(point.xy,-bounds+radius,bounds-radius))/(radius*radius);
    hit.normal=edge/max(.0001,length(edge));
    hit.point=point; hit.face=face; hit.hit=true;
    return hit;
}
float3 housing(MeterHit h,float depth,bool chip) {
    float level=h.point.z/depth;
    float path=dot(h.point.xy,float2(-h.normal.y,h.normal.x));
    float incident=dot(h.normal,h.eye.xy);
    float flat=1.-smoothstep(.001,.045,abs(h.normal.x*h.normal.y));
    float grain=noise(floor(float2(path*325.,level*95.)));
    float glint=gauss(path-.52*h.eye.x+.12*level,.19);
    float3 finish=steel*(.14+.35*incident+.21*glint+.07*grain);
    float3 c=ink+.63*finish;
    if(chip) {
        float pins=abs(fract(path*22.)-.5);
        c=ink+finish*.13+flat*copper(.56+.27*glint)*line(pins,.19,.055)*line(level-.12,.50,.054);
        c+=steel*.40*gauss(level-.77,.047)+copper(.78)*gauss(level+.62,.049);
        c+=copper(.42)*gauss(level-.62,.036);
        c+=ice*.28*gauss(level+.89,.034);
    } else {
        c+=.11*steel*wave(level*190.);
        c=mix(c,ink+.09*steel,line(level-.18,.057,.012));
        c+=copper(.88)*gauss(level-.25,.028);
        c+=ice*(.20+.57*glint)*gauss(level-.84,.024);
        c*=.43+.57*smoothstep(-1.,-.84,level);
        float edge=box(float2(abs(fract(path*11.)-.5),level+.31),float2(.20,.28),.14);
        c=mix(c,ink,flat*(1.-smoothstep(-.035,.018,edge)));
        c+=.22*flat*steel*gauss(edge-.005,.033);
    }
    return c*(.49+.51*saturate(incident))+.14*ice*glint;
}
void instrumentFace(thread Surface &f,float2 uv,constant Frame &u,float aa,bool chip) {
    float2 angles=u.view.xy;
    float2 canvas=u.screen.xy/min(u.screen.x,u.screen.y);
    float unfold=u.view.z;
    float aspect=min(1.48,canvas.x);
    float2 stretch=chip ? float2(.82*aspect,.94)
                        : float2(mix(aspect,canvas.x*1.044,unfold),1.+.60*unfold);
    float2 body=chip ? float2(1.09,.883):float2(1.025,.624);
    float depth=chip?.12:.19;
    float corner=chip?.126:.187;
    float zoom=u.flow.z;
    float2 plane=uv/zoom;
    MeterHit hit=meterHit(plane,angles,body*stretch,depth,corner*stretch);
    if(!hit.hit) return;
    float2 local=hit.point.xy/stretch;
    if(!hit.face) {
        f.paint(housing(hit,depth,chip),1.);
    } else {
        float feather=aa/max(.40,zoom*hit.eye.z);
        if(chip) thermal(f,local,u,feather);
        else power(f,local,u,feather);
        float fresnel=pow(1.-saturate(hit.eye.z),2.);
        float band=gauss(local.x+.36*local.y-.91*hit.eye.x,.12);
        f.c+=ice*(.17*fresnel+.15*band*(1.-hit.eye.z));
    }
}

// One physical group per module. The exploded pose is face-on so every reading can be read.
void silicon(thread Surface &f,float2 uv,constant Frame &u,float aa,bool graphics) {
    float split=u.view.z;
    float az=u.view.x, pitch=u.view.y;
    float scale=mix(.84/(.94+.18*abs(sin(az*2.))),1.,split);
    Ray ray=orbit(uv,az,pitch,scale);
    float3 traceLight=u.tint.rgb;
    float time=u.screen.z;
    float2 p=ray.at(-.09);
    float d=box(p,float2(1.042,.961),.082);
    float3 c=alloy(atan2(p.y,p.x),d*8.,noise(p))*.42;
    f.paint(c, (1.-smoothstep(-aa,aa,d))*(1.-split));
    p=ray.at(.0);
    d=box(p,float2(1.042,.961),.082);
    if(d<aa) {
        c=traces(p,time,traceLight,graphics?max(0.,u.load.w):u.tint.a)*.74;
        c+=steel*.49*line(d+.009,.007,aa)+copper(.74)*line(d+.033,.004,aa);
        if(graphics) {
            float uline=saturate((p.x+.88)/1.76);
            c+=traceLight*gauss(p.y,.018)*step(uline,u.load.w);
            c+=float3(.13,.73,1.)*gauss(p.y-.043,.007)*step(uline,u.motion.x);
            c+=float3(.99,.37,.59)*gauss(p.y+.043,.007)*step(uline,u.motion.y);
        }
        float2 nut=abs(p)-float2(.968,.89);
        if(length(nut)<.037) c=screw(nut/.037,1.);
        f.paint(c,(1.-smoothstep(-aa,aa,d))*(1.-split));
    }
    int groups=graphics?int(u.banks.w):int(u.banks.z);
    if(groups==0) {
        float2 q=ray.at(.105);
        float edge=box(q,float2(.801,.7),.07);
        float level=graphics?u.load.w:u.tint.a;
        float k=fract((q.x+.71)*32.);
        float wavefront=saturate(.5+level*.49-q.x*.64-.5);
        float3 glow=traceLight*(.2+.7*smoothstep(.0,.005,wavefront))*(.65+.35*wave(q.y*28.-time*3.));
        float3 surface=ink+.08*traceLight+glow*line(k-.5,.23,.07)*line(abs(q.y)-.46,.11,.01);
        f.paint(surface+gauss(edge+.025,.008)*traceLight,1.-smoothstep(-aa,aa,edge));
        return;
    }
    float stepY=1.88/float(groups);
    float halfHeight=stepY*(.433-.021*split);
    float width=.895+.081*split;
    for(int j=0;j<groups;j++) {
        float4 info=u.group[j];
        int n=int(info.y);
        if (n<1) continue;
        float cy=(float(groups-1)*.5-float(j))*stepY;
        bool superCore=!graphics && info.z>.5;
        float3 tone=graphics?float3(.65,.44,1.):superCore?float3(1.,.65,.19):info.z<-.5?float3(.19,.88,.63):float3(.15,.72,1.);
        float used=graphics?max(0.,u.load.w):max(0.,info.w);
        float dz=superCore?.14:.086;
        Hit support=intersection(ray,float3(0.,cy,dz*.5),float3(width,halfHeight,dz*.5));
        if(support.side>.5) {
            float2 q=support.pt.xy;
            float e=box(q,float2(width,halfHeight),.055);
            c=ink+.09*steel+.14*tone*gauss(support.pt.z,.007);
            c+=copper(.71)*.56*step(.55,fract(q.x*53.));
            if(support.top>.5) {
                c=ink+tone*.086+steel*.04*noise(floor(q*310.));
                c+=tone*.66*gauss(e+.017,.006)+ice*.51*gauss(e+.004,.003);
                float2 t=float2(q.x,q.y-halfHeight+.077);
                float tiles=fract(t.x*58.);
                float bus=wave(25.*t.x+time*3.);
                c+=tone*(.18+.52*used*bus)*line(t.y,.035,aa)*smoothstep(.06,.24,tiles)*(1.-split);
            }
            f.paint(c,1.);
        }
        int rows=graphics?2:1;
        int cols=(n+rows-1)/rows;
        float reserved=groups<=4?.173:halfHeight*.75;
        float2 size=float2((2.*width-.112)/float(cols),(halfHeight*2.-reserved)/float(rows));
        float gap=superCore?.011:.019;
        float2 board=ray.at(dz+.018)-float2(0.,cy-.054*reserved/.173);
        float2 grid=board/size+float2(cols,rows)*.5;
        if(any(grid<0.) || any(grid>=float2(cols,rows))) continue;
        int2 ij=int2(floor(grid));
        int i=ij.x+(rows-1-ij.y)*cols;
        if(i>=n) continue;
        float2 q=(fract(grid)-.5)*size;
        float2 inset=float2(gap);
        if(!graphics && !superCore) inset+=float2(.018,.028)*(1.-split);
        float2 halfSize=size*.5-min(inset,size*.16);
        float b=box(q,halfSize,min(.026,.7*min(halfSize.x,halfSize.y)));
        if (b>aa) continue;
        int index=int(info.x)+i;
        float level=graphics?.43:u.cores[index/4][index%4];
        bool off=graphics && (int(info.z)&(1<<i))==0;
        float2 cell=fract(grid);
        float bevel=gauss(b+.006,.008);
        float stripe=wave((cell.y+.02*sin(8.*cell.x))*164.);
        float2 sub=fract(cell*float2(graphics?4:3,graphics?4:2))-.5;
        float pad=box(sub,float2(.447),.026);
        float etched=.48+.3*stripe+.22*wave(cell.x*79.);
        float pattern=gauss(pad,.034);
        float3 light=mix(tone,ice,saturate(level)*.46);
        c=ink+.09*steel+tone*.09;
        if(!off && level>=0.) {
            float bright=sqrt(saturate(level));
            c+=light*(.16+.79*bright)*etched;
            c+=light*(.15+.39*bright)*pattern;
            c+=light*(.39+.42*bright)*bevel;
            c+=ice*.17*gauss(q.x+.26*q.y-.07,.018);
            if(!graphics && abs(float(index)-u.motion.w)<.1) c+=ice*.78*gauss(b+.018,.007);

            c*=1.-.56*split;
        } else if(off) {
            c=ink+.074*steel*step(.5,fract(12.*(cell.x+cell.y)))+.13*steel*bevel;
        }
        f.paint(c,1.-smoothstep(-aa,aa,b));
    }
}

void memoryBoard(thread Surface &f, float2 uv, constant Frame &u,float aa) {
    // Exploded view separates unified memory on the SoC package from the storage board.
    float split=u.view.z;
    float az=u.view.x;
    float2 frame=u.screen.xy/min(u.screen.x,u.screen.y)*2.21;
    float size=min(frame.x*.49/1.82,frame.y/2.065);
    float zoom=mix(.84-.09*abs(sin(2.*az)),size,split);
    uv.x+=frame.x*.252*split;
    Ray ray=orbit(uv,az,u.view.y,zoom);
    float3 ram=float3(.079,.80,1.), zipped=float3(.67,.49,1.), disk=float3(1.,.65,.22);
    float2 p=ray.at(-.06);
    float d=box(p,float2(1.009,1.039),.085);
    float3 c=traces(p,0.,ram,-1.)*.72;
    c+=steel*.4*line(d+.011,.007,aa)+copper(.74)*line(d+.035,.004,aa);
    f.paint(c,(1.-smoothstep(-aa,aa,d))*(1.-split));
    float upper=.366+.103*split, lower=-.546-.115*split;
    bool inbound=u.memory.z>0.,outbound=u.memory.w>0.;
    for(int i=0;i<2;i++) {
        bool top=i==0;
        float y=top?upper:lower;
        float2 extent=top?float2(.884,.469):float2(.825,.271);
        float3 tone=top?ram:disk;
        Hit base=intersection(ray,float3(0.,y,.047),float3(extent,.057));
        if(base.side>.5) {
            float2 q=base.pt.xy;
            float e=box(q,extent,.036);
            c=ink+steel*.11+.11*wave(q.x*94.);
            if(base.top>.5) {
                c=traces(q,0.,tone,-1.)*.61;
                c+=steel*.51*gauss(e+.008,.007)+tone*.45*gauss(e+.035,.006);
                float2 holes=abs(q)-extent+.086;
                if(length(holes)<.039) c=screw(holes/.039,.21);
            }
            f.paint(c,1.);
        }
    }
    // Monolithic package drawing. The two RAM fields show the same overall capacity breakdown.
    p=ray.at(.129)-float2(0.,upper);
    float die=box(p,float2(.342,.344),.034);
    if(die<.004) {
        float t=atan2(p.y,p.x);
        c=alloy(t,die*7.,noise(floor(p*362.)))*.52;
        if(die<-.031) {
            float2 q=fract(p*float2(8.,10.))-.5;
            c=ink+.12*steel+ram*(.067+.11*gauss(box(q,float2(.43),.035),.062));
            c+=ice*.16*gauss(p.x+p.y*.65,.076);
            c+=ice*.45*gauss(die+.041,.004);
        }
        f.paint(c,1.);
    }
    for(int i=0;i<2;i++) {
        float s=i==0?-1.:1.;
        float x=s*(.569+.072*split);
        Hit mem=intersection(ray,float3(x,upper,.158),float3(.157,.344,.063));
        if(mem.side>.5) {
            float2 q=mem.pt.xy;
            float2 unit=q/float2(.314,.688)+.5;
            float bar=unit.y;
            float3 led=bar<u.memory.y?zipped:ram;
            float e=box(q,float2(.157,.344),.019);
            c=steel*.17+ink;
            if(mem.top>.5) {
                float cell=fract(unit.y*16.);
                float pin=line(cell-.5,.39,.04)*line(q.x,.131,aa);
                c=ink+steel*.12;
                c+=led*(.106+.85*step(bar,u.memory.x))*pin*(.7+.24*wave(q.x*51.));
                c+=ice*.49*gauss(e+.008,.006);
                c+=led*.31*gauss(bar-u.memory.x,.028);
            }
            f.paint(c,1.);
        }
        p=ray.at(.153)-float2(.313*s,lower);
        float e=box(p,float2(.269,.169),.023);
        if(e<aa) {
            float2 cell=fract(p*float2(26.,37.))-.5;
            float g=box(cell,float2(.428),.077);
            float bar=(p.x+.269)/.538;
            c=ink+.093*steel+disk*.65*gauss(e+.009,.005);
            c+=disk*(.095+.73*step(bar,u.motion.z))*(.21+.79*smoothstep(.0,.13,-g));
            c+=ice*.12*gauss(p.x+.21*p.y+.12,.043);
            f.paint(c,1.-smoothstep(-aa,aa,e));
        }
    }
    // Trace a page all the way between the two packages. There is no permanent bus.
    for(int i=0;i<2;i++) {
        if(i==0 ? !inbound : !outbound) continue;
        float dir=i==0?1.:-1.;
        float path=(inbound && outbound)?dir:1.;
        float t=i==0?u.flow.x:u.flow.y;
        float3 tone=i==0?ram:disk;
        float2 point=ray.at(.17);
        float pos=(point.y-lower)/(upper-lower);
        float s=i==0 ? pos:1.-pos;
        float px=mix(.313,.569,smoothstep(.04,.96,pos));
        float dx=point.x+path*px;
        float dy=(s-t)*(upper-lower);
        float fade=smoothstep(-.08,.08,s)*(1.-smoothstep(.92,1.08,s));
        float trail=gauss(dx,.029)*gauss(dy+.094,.144)*fade;
        float pulse=gauss(dx,.14)*gauss(dy,.123);
        float tile=box(float2(dx,dy),float2(.06,.048),.017);
        float ring=(1.-smoothstep(.08,.35,min(t,1.-t)))*gauss(length(float2(dx,dy))-.15,.021);
        f.paint(tone,trail+.48*pulse+.62*ring);
        f.paint(ink,line(tile,.019,aa));
        f.paint(mix(tone,float3(1.),.60),1.-smoothstep(-aa,aa,tile));
        float2 anchor=float2(-path*mix(.313,.569,smoothstep(.04,.96,(upper-.469+lower+.271-2.*lower)*.5/(upper-lower))),
                             (upper-.469+lower+.271)*.5);
        float2 arrow=point-anchor; arrow.y*=dir;
        float e=segment(float2(abs(arrow.x),arrow.y),float2(0.,.041),float2(.065,-.018));
        f.paint(ink,line(e,.034,aa)); f.paint(tone+.13*ice,line(e,.017,aa));
    }
}

fragment float4 shade(float4 pos [[position]],constant Frame &u [[buffer(0)]]) {
    float aa=2.21/min(u.screen.x,u.screen.y);
    float2 uv=(pos.xy-u.screen.xy*.5)*float2(1,-1)*aa;
    float sd=length((uv+float2(0.,.066))*float2(1.,1.05));
    float a=(u.view.w<.5?.62:.093)*(1.-smoothstep(.49,1.107,sd));
    if(u.view.w==5.) a*=1.-u.view.z;
    Surface f={float3(0.),a};
    switch(int(u.view.w)) {
        case 0: fan(f,uv,u,aa); break;
        case 1: {
            float split=u.view.z;
            instrumentFace(f,uv,u,aa,true);
            float opacity=1.-smoothstep(.28,.92,split);
            f.alpha*=opacity; f.c*=opacity;
            break;
        }
        case 2: instrumentFace(f,uv,u,aa,false); break;
        case 3: silicon(f,uv,u,aa,false); break;
        case 4: silicon(f,uv,u,aa,true); break;
        case 5: memoryBoard(f,uv,u,aa); break;
    }
    float3 c=clamp(f.c,0.,f.alpha);
    c+=(noise(pos.xy)-.5)*.008*f.alpha;
    return float4(c,f.alpha);
}
