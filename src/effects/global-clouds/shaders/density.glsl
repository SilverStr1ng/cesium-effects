precision highp sampler3D;
uniform sampler2D u_weather;
uniform sampler3D u_noise;
uniform sampler3D u_voxels;
uniform sampler3D u_cloudOptics;
uniform sampler3D u_cloudComponents;
uniform sampler3D u_cirrus;
uniform sampler2D u_iceRibbon;
uniform sampler3D u_iceAnisotropic;
uniform bool u_opticsReady;
// Runtime bound avoids ANGLE expanding texture-heavy column loops. This fixes
// the radial maximum at 12 and the anisotropic maximum at 36 x 12, all qualities.
uniform float u_columnGrid;
uniform bool u_voxelReady,u_skipVoxels;
vec4 voxelShape(vec3 p,float footprint);
float voxelBodyDepth(vec3 p,float footprint);
uniform float u_base,u_thickness,u_coverage,u_density,u_detail,u_windAngle,u_seed,u_evolution,u_windSpeed;
uniform float u_cloudType,u_highBase,u_highThickness,u_highCoverage,u_highAngle;
uniform float u_highType,u_highOpticalDepth,u_highAnisotropy,u_highAlbedo,u_highMultiple;
uniform float u_highFilterGrid;
#ifdef CLOUD_DIAGNOSTICS
vec4 cloudWork=vec4(0); // distribution builds, spatial taps, table queries, legacy cache hits
vec3 cloudCacheMiss=vec3(0); // anchor movement, footprint, slant
vec2 cloudBranchWork=vec2(0); // resolved/statistical segment calls
vec3 cloudDensityWork=vec3(0); // near density calls, local body queries, opaque exits
#endif
int cloudLayer=0;
float cloudSlant=1.;
vec3 cloudRay=vec3(0,0,1);
vec3 cloudScreenRight=vec3(1,0,0),cloudScreenUp=vec3(0,1,0);
float cloudStep=0.;
// 0 = automatic (probes), 1 = resolved segment, 2 = statistical segment.
// Production blends completed segment L/T, never extinction coefficients.
int cloudRepresentation=0;
float farCloudWeight(float footprint){
    if(!u_opticsReady)return 0.;
    if(cloudRepresentation==1)return 0.;
    if(cloudRepresentation==2)return 1.;
    return smoothstep(.35,2.,footprint);
}
float layerBase(){return cloudLayer==0?u_base:u_highBase;}
float layerThickness(){return cloudLayer==0?u_thickness:u_highThickness;}
// Independent of absolute altitude: the same morphology can be moved vertically.
// Weather selects a continuous stratocumulus/cumulus blend in automatic mode.
float cloudTypeValue(float weather){return u_cloudType<.5?mix(.45,1.,smoothstep(.25,.75,weather)):(u_cloudType-1.)*.5;}
float cloudTypeTop(float type){return mix(mix(.26,.58,smoothstep(0.,.5,type)),1.,smoothstep(.5,1.,type));}
vec3 advect(vec3 p){float c=cos(u_windAngle),s=sin(u_windAngle);return vec3(c*p.x-s*p.y,s*p.x+c*p.y,p.z);}
vec2 weatherUV(vec3 p){
    vec3 n=normalize(p);float height=float(textureSize(u_weather,0).y);
    float latitude=asin(clamp(n.z,-1.,1.))/PI+.5;
    return vec2(atan(n.y,n.x)/(2.*PI)+.5,(latitude*(height-1.)+.5)/height);
}
vec2 regionalNoise(vec3 q,float footprint){
    vec2 regional=textureLod(u_weather,weatherUV(q),0.).ba;
    return vec2(regional.x,mix(.5,regional.y,1.-smoothstep(20.,90.,footprint)));
}
vec4 cellular(vec3 q,float scale,float footprint){
    float lod=max(0.,log2(max(.001,footprint)*64./scale));
    return textureLod(u_noise,q/scale,lod);
}
vec3 cloudWarp(vec3 q){
    vec3 warp=cellular(q,71.3,.01).rga;
    return (warp-.5)*3.4;
}
// Shared world envelope for resolved voxels and statistical child columns.
// A smooth signed field connects banks; cellular distance alone isolates each
// peak into similarly spaced islands. Cumulus keeps more local lobes than the
// sheet types. The two fetches also supply the continuous position warp.
float cloudCluster(vec3 column,float cover,float type){
    column+=vec3(.20,.13,.07)*u_evolution;
    vec4 bank=cellular(column,213.9,.04);
    vec4 lobes=cellular(column+(bank.rga-.5)*11.4+u_seed*.43,71.3,.04);
    float cell=mix(lobes.a,bank.a,mix(.62,.45,type));
    float threshold=mix(.61,.36,cover)-.035*(1.-type);
    return smoothstep(threshold-.05,threshold+.085,cell);
}
// The connected body has its own WORLD support, independent of empty voxels.
// R = vertical tau (density=1), G/B = bottom/top fractions of the main shell.
// The 213.9/71.3 km envelope domains have 42.78/14.26 km A lattices.
// Support combines 14.26 and 4.78 km lattices; the latter sculpts lobes,
// rather than independently cutting every large body into small islands.
// Both ends sample these same local boundaries before integrating L/T.
vec3 cloudBody(vec3 column,float cover,float type,float cluster){
    column+=vec3(.81,.27,.13)*u_evolution;
    #ifdef CLOUD_DIAGNOSTICS
    cloudDensityWork.y+=1.;
    #endif
    vec4 shape=cellular(column+u_seed*.19,23.9,.04);
    float bankShape=cellular(column+u_seed*.19,71.3,.04).a;
    float support=mix(bankShape,shape.a,mix(.25,.45,type));
    // The middle scale determines genuine through-holes as well as the top;
    // even a saturated synoptic envelope is not a uniform ceiling. Sheet
    // types connect at lower thresholds; cumulus retains separated tall heads.
    float strength=smoothstep(mix(.36,.42,type),mix(.63,.70,type),support+.1*(cluster-.5));
    float bottom=.015+.045*shape.a;
    // Independent 3/7, 7/13 and 13/23-cycle lobes sculpt the roof;
    // the five-cycle A field still determines connected support and holes.
    vec2 roof=cellular(column+u_seed*.61,4.7,.04).rg;
    vec2 cap=sqrt(max(vec2(0),1.-pow(clamp((1.-roof)/.85,0.,1.),vec2(2))));
    float billow=dot(shape.rgb-vec3(shape.a),vec3(.35,.2,.1))+dot(cap-.75,vec2(.35,.15));
    float rise=clamp(mix(.38,.72,type)+mix(.20,.28,type)*shape.a+billow,.15,1.12);
    float top=bottom+cloudTypeTop(type)*rise*sqrt(max(0.,cluster*strength));
    top=min(1.,max(bottom+.001,top));
    float tau=9.*u_thickness*mix(.16,.30,type)*pow(cluster,1.6)*strength*smoothstep(0.,.2,cover)*mix(.65,1.,shape.a);
    return vec3(tau,bottom,top);
}
const float CLOUD_RESIDUAL_WEIGHT=.12;
vec3 resolvedBody=vec3(0);
float resolvedBodyRho=0.;
float columnProfile(float h);
float bodyProfileDensity(vec3 body,vec3 p){
    if(body.x<=0.||body.z<=body.y)return 0.;
    float height=u_thickness*(body.z-body.y),h=(length(p)-Rg-u_base-u_thickness*body.y)/height;
    return body.x*u_density*columnProfile(h)/height;
}
float lobes(vec3 q,float footprint){
    vec4 a=cellular(q+u_seed*.23,7.83,footprint);
    vec3 rotated=vec3(dot(q,vec3(.36,.48,-.8)),dot(q,vec3(-.8,.6,0)),dot(q,vec3(.48,.64,.6)));
    vec4 b=cellular(rotated+u_seed*.31,13.57,footprint);
    return dot(a.rgb-vec3(.5),vec3(1.2,.55,.25))+(b.r-.5)*.35;
}
float shapeNoise(vec3 q){return lobes(q+cloudWarp(q),.002);}
vec2 cloudWeather(vec3 p,float footprint){
    vec4 w=textureLod(u_weather,weatherUV(advect(p)),0.);
    float cover=clamp((w.r+u_coverage-1.)/max(.05,u_coverage),0.,1.);
    if(cover>0.)cover=clamp(cover+(w.b-.5)*.7+(w.a-.5)*1.3,0.,1.);
    return vec2(cover,cloudTypeValue(w.g));
}
vec4 materialOptics(float cut,float type,float scale){
    if(scale<=0.)return vec4(0);
    #ifdef CLOUD_DIAGNOSTICS
    cloudWork.z+=1.;
    #endif
    vec3 uv=vec3(clamp(cut/.52,0.,1.),type,clamp((log2(max(.03125,scale))+5.)/12.,0.,1.));
    vec4 moments=texture(u_cloudOptics,(uv*31.+.5)/32.);
    float thin=min(1.,scale/.03125);
    return vec4(moments.r*thin,moments.g/max(1./255.,1.-moments.g)*scale,moments.b*thin,moments.a*thin);
}
vec4 farMoments=vec4(0);
vec3 farAnchor=vec3(1e8);
float farTop=1.,farFootprint=-1.,farSlant=-1.,farShape=64.;
// Segment responses are accumulated before averaging the subcolumns. Q(s)
// starts at the ACTUAL clipped observation point, including an inside camera.
// A single distribution is retained through all height intervals of that shell.
const int FAR_RESPONSE_LIMIT=8;
uniform float u_columnSections,u_columnQuadrature,u_columnOrders,u_columnComponents;
vec4 farResponse[FAR_RESPONSE_LIMIT+1];
vec3 farSunResponse[FAR_RESPONSE_LIMIT],farMoonResponse[FAR_RESPONSE_LIMIT];
vec3 farPathOrigin,farPathDirection,farSunDirection,farMoonDirection;
vec2 farPath;
int farResponseCount=8;
float farPathCurve=0.;
bool farBuildingResponse=false,farSunActive=false,farMoonActive=false;
bool farCommonMode=false;
float farCommonFraction=1.;
float farNode(int i){float x=float(i)/float(farResponseCount);return mix(farPath.x,farPath.y,mix(x,x*x,farPathCurve));}
float columnProfile(float h){return h<=0.||h>=1.?0.:12.*h*(1.-h)*(1.-h);}
float columnCdf(float h){h=clamp(h,0.,1.);return h*h*(6.-8.*h+3.*h*h);}
// Gauss integration on the finite spherical child shell. The lower shell is
// already clipped by the caller; this also clips each child's distinct top.
// Four points per half avoid a plane-parallel 1/mu singularity at tangency.
float bodyPathProfile(vec3 origin,vec3 direction,vec2 path,float bottom,float top){
    if(top<=bottom||path.y<=path.x)return 0.;
    float base=u_base+u_thickness*bottom,height=u_thickness*(top-bottom);
    // On a short steep leg the clamped profile CDF clips both boundaries
    // directly. Use the same endpoint-mean radial approximation as below,
    // before doing sphere intersections and splitting the shell. Curvature
    // error is checked against the independent spherical path quadrature.
    vec3 begin=origin+direction*path.x,finish=origin+direction*path.y;
    float rb=length(begin),re=length(finish),mu=dot(begin+finish,direction)/(rb+re);
    if(abs(mu)>.25&&path.y-path.x<20.)
      return abs(columnCdf((re-Rg-base)/height)-columnCdf((rb-Rg-base)/height))/abs(mu);
    vec2 outer=sphere(origin,direction,Rg+base+height);
    path=vec2(max(path.x,outer.x),min(path.y,outer.y));
    if(path.y<=path.x)return 0.;
    vec2 inner=sphere(origin,direction,Rg+base);
    float sum=0.;
    for(int section=0;section<int(u_columnSections);section++){
      vec2 part=section==0?vec2(path.x,min(path.y,inner.x)):vec2(max(path.x,inner.y),path.y);
      if(inner.y<=path.x||inner.x>=path.y){if(section>0)break;part=path;}
      if(part.y<=part.x)continue;
      vec3 first=origin+direction*part.x,last=origin+direction*part.y;
      float r0=length(first),r1=length(last),meanMu=dot(first+last,direction)/(r0+r1);
      // On short, steep paths curvature is second order. Use the integrated
      // cubic profile with the exact endpoint mean radial velocity. The dot
      // identity avoids subtracting two almost equal planetary radii for mu.
      // Grazing/long paths retain spherical quadrature and are tested separately.
      if(abs(meanMu)>.25&&part.y-part.x<20.){
        sum+=abs(columnCdf((r1-Rg-base)/height)-columnCdf((r0-Rg-base)/height))/abs(meanMu);continue;
      }
      float mid=(part.x+part.y)*.5,radius=(part.y-part.x)*.5;
      for(int j=0;j<int(u_columnQuadrature);j++){
        float x=j==0?-.8611363116:j==1?-.3399810436:j==2?.3399810436:.8611363116;
        float w=j==0||j==3?.3478548451:.6521451549;
        float h=(length(origin+direction*(mid+radius*x))-Rg-base)/height;
        sum+=w*columnProfile(h)*radius/height;
      }
    }
    return sum;
}
float columnPathProfile(vec3 origin,vec3 direction,vec2 path,float top){return bodyPathProfile(origin,direction,path,0.,top);}
// A response bin can straddle a child's cloud top. Sampling light at the bin's
// geometric midpoint then lights absorbed photons from outside that cloud.
// Locate its median absorbed optical depth in the actual local body profile.
// Only monotone radial legs use the inverse CDF; tangent-crossing bins retain
// their finite-path midpoint (a separately measured long-path approximation).
vec3 bodyResponsePoint(float start,float end,vec3 body,float deltaTau){
    vec3 first=farPathOrigin+farPathDirection*start,last=farPathOrigin+farPathDirection*end;
    if(deltaTau<.00001||dot(first,farPathDirection)*dot(last,farPathDirection)<=0.)return (first+last)*.5;
    float height=u_thickness*(body.z-body.y),base=Rg+u_base+u_thickness*body.y;
    float a=columnCdf((length(first)-base)/height),b=columnCdf((length(last)-base)/height);
    float median=deltaTau<.001?.5:-log(.5*(1.+exp(-deltaTau)))/deltaTau;
    float target=mix(a,b,median),lo=0.,hi=1.;
    for(int j=0;j<10;j++){float h=(lo+hi)*.5;if(columnCdf(h)<target)lo=h;else hi=h;}
    vec2 roots=sphere(farPathOrigin,farPathDirection,base+height*(lo+hi)*.5);
    float t=abs(roots.x-(start+end)*.5)<abs(roots.y-(start+end)*.5)?roots.x:roots.y;
    return farPathOrigin+farPathDirection*clamp(t,start,end);
}
void accumulateColumnResponse(float cut,float type,float scale,float weight,vec3 body){
    // Positive, correlated depth components, fetched ONCE per spatial column.
    // RG encodes log(1+tau)/log(65) in 16 bits; B is population / 256;
    // A is mean interior. Zero-depth population is implicit and remains clear.
    // Do not confuse this probability with CloudOptics.A = P(T < .9).
    vec3 component[9];float population=0.;
    for(int k=0;k<int(u_columnComponents);k++){
      vec4 value=texture(u_cloudComponents,vec3((vec2(clamp(cut/.52,0.,1.),type)*31.+.5)/32.,(float(k)+.5)/8.));
      float tau=(exp((value.r*65280.+value.g*255.)/65535.*log(65.))-1.)*scale*CLOUD_RESIDUAL_WEIGHT*smoothstep(0.,.5,body.x);
      component[k]=vec3(tau,value.b*255./256.,value.a);population+=component[k].y;
      #ifdef CLOUD_DIAGNOSTICS
      cloudWork.z+=1.;
      #endif
    }
    // The old voxel-empty population can now contain the independent body.
    component[8]=vec3(0,max(0.,1.-population),0);
    float top=cloudTypeTop(type),previous=0.,previousBody=0.;
    float interiorSum[9];for(int k=0;k<9;k++)interiorSum[k]=0.;
    for(int i=1;i<=farResponseCount;i++){
      float end=farNode(i),start=farNode(i-1);
      float cumulative=farCommonMode?farCommonFraction*float(i)/float(farResponseCount):columnPathProfile(farPathOrigin,farPathDirection,vec2(farPath.x,end),top);
      float bodyCumulative=body.x*u_density*(farCommonMode?cloudSlant*cumulative:bodyPathProfile(farPathOrigin,farPathDirection,vec2(farPath.x,end),body.y,body.z));
      vec3 p=farCommonMode?farPathOrigin+farPathDirection*((start+end)*.5):bodyResponsePoint(start,end,body,bodyCumulative-previousBody);
      bool sun=farSunActive&&!planetOccludes(p,farSunDirection),moon=farMoonActive&&dot(normalize(p),farSunDirection)<.04&&!planetOccludes(p,farMoonDirection);
      float sunPath=sun?columnPathProfile(p,farSunDirection,vec2(0,1.5),top):0.,moonPath=moon?columnPathProfile(p,farMoonDirection,vec2(0,1.5),top):0.;
      float bodySun=sun?body.x*u_density*bodyPathProfile(p,farSunDirection,vec2(0,1.5),body.y,body.z):0.;
      float bodyMoon=moon?body.x*u_density*bodyPathProfile(p,farMoonDirection,vec2(0,1.5),body.y,body.z):0.;
      float depth=max(0.,min(length(p)-Rg-u_base-u_thickness*body.y,Rg+u_base+u_thickness*body.z-length(p)));
      float bodyRho=bodyProfileDensity(body,p),inside=(1.-exp(-3.*depth))*smoothstep(.1,3.,bodyRho);
      for(int k=0;k<=int(u_columnComponents);k++){
        vec3 c=component[k];float tau=c.x*cumulative+bodyCumulative,T=exp(-tau),absorbed=max(0.,exp(-c.x*previous-previousBody)-T),w=weight*c.y;
        float interior=mix(c.z,inside,bodyRho/(bodyRho+c.x*columnProfile((length(p)-Rg-u_base)/(u_thickness*top))/(u_thickness*top)+.00001));
        interiorSum[k]+=absorbed*interior;
        farResponse[i]+=w*vec4(1.-T,interiorSum[k],tau>-log(.9)?1.:0.,tau);
        // Use the resolved voxel model's scattering-order probability and
        // forward extinction for EACH component before averaging its L/T.
        // Omitting these made the far branch brighter when quality/LOD changed.
        float probability=mix(.18,1.,interior);
        if(sun){
          float forward=smoothstep(.35,.95,dot(farPathDirection,farSunDirection));
          vec3 extinction=vec3(1.,mix(.55,.32,forward*interior),mix(.28,.12,forward*interior));
          farSunResponse[i-1]+=w*absorbed*vec3(1.,probability,probability)*exp(-(c.x*sunPath+bodySun)*extinction);
        }
        if(moon){
          float forward=smoothstep(.35,.95,dot(farPathDirection,farMoonDirection));
          vec3 extinction=vec3(1.,mix(.55,.32,forward*interior),mix(.28,.12,forward*interior));
          farMoonResponse[i-1]+=w*absorbed*vec3(1.,probability,probability)*exp(-(c.x*moonPath+bodyMoon)*extinction);
        }
      }
      previous=cumulative;previousBody=bodyCumulative;
    }
}
// Midpoint rules 4, 12, 36 are nested. Weights blend completed optical moments,
// not the noise or extinction before their nonlinear transfer functions.
float columnRuleWeight(int index,int grid,float medium,float fine){
    float w=fine/float(grid);
    if(grid<=12||(index%3)==1)w+=medium*(1.-fine)/12.;
    if(grid==4||(grid==12&&(index%3)==1)||(grid==36&&(index%9)==4))w+=(1.-medium)/4.;
    return w;
}
// Inverse CDF of the minor-axis projection of a uniform square. The projected
// footprint is a parallelogram, not its bounding rectangle. Area-uniform strips
// preserve E[T] and holes at every screen rotation without wasting taps outside.
float columnStrip(float u,vec2 minor){
    float a=.5*min(abs(minor.x),abs(minor.y)),b=.5*max(abs(minor.x),abs(minor.y));
    float q=min(u,1.-u);
    float y=a>1e-6&&q<a/(2.*b)?-a-b+sqrt(8.*a*b*q):2.*b*q-b;
    return u<.5?y:-y;
}
void columnStripBounds(float y,vec2 row,inout vec2 bounds){
    if(abs(row.x)<1e-6)return;
    vec2 hit=(vec2(-.5,.5)-row.y*y)/row.x;
    bounds=vec2(max(bounds.x,min(hit.x,hit.y)),min(bounds.y,max(hit.x,hit.y)));
}
// The radial rule is retained; only projected anisotropic supports use the
// principal-axis rule. At most 432 taps (576 within the narrow 1.05-1.25
// anisotropy blend). Production builds this rule once per finite segment;
// the legacy point-density cache remains only for compatibility diagnostics.
void prepareFarColumns(vec3 p,float footprint){
    vec3 column=normalize(p)*(Rg+u_base);
    #ifdef CLOUD_DIAGNOSTICS
    bool positionMiss=distance(column,farAnchor)>=max(.25,footprint*.5),footprintMiss=abs(footprint-farFootprint)>=max(.01,footprint*.05),slantMiss=abs(cloudSlant-farSlant)>=cloudSlant*.05;
    if(!farBuildingResponse&&!positionMiss&&!footprintMiss&&!slantMiss)cloudWork.w+=1.;
    else{cloudWork.x+=1.;cloudCacheMiss+=vec3(positionMiss?1.:0.,footprintMiss?1.:0.,slantMiss?1.:0.);}
    #endif
    if(!farBuildingResponse&&distance(column,farAnchor)<max(.25,footprint*.5)&&abs(footprint-farFootprint)<max(.01,footprint*.05)&&abs(cloudSlant-farSlant)<cloudSlant*.05)return;
    farAnchor=column;farFootprint=footprint;farSlant=cloudSlant;farMoments=vec4(0);farTop=0.;
    // Transport the camera footprint onto the local tangent plane. A world-Z
    // / world-Y frame switch would rotate the filter abruptly near the poles.
    // Rodrigues' shortest rotation has no longitude seam. The grazing stretch
    // uses the same bounded slant as transport, continuously through tangency.
    vec3 n=normalize(column),rotation=cross(-cloudRay,n);
    float denominator=max(.001,1.-dot(cloudRay,n));
    vec3 east=cloudScreenRight-cloudRay*dot(cloudRay,cloudScreenRight);
    vec3 north=cloudScreenUp-cloudRay*dot(cloudRay,cloudScreenUp);
    east+=cross(rotation,east)+cross(rotation,cross(rotation,east))/denominator;
    north+=cross(rotation,north)+cross(rotation,cross(rotation,north))/denominator;
    vec3 tangent=cloudRay-n*dot(n,cloudRay);
    float stretch=(cloudSlant-1.)/max(1e-6,dot(tangent,tangent));
    east+=tangent*dot(east,tangent)*stretch;north+=tangent*dot(north,tangent)*stretch;
    // Singular axes of the COMPLETE screen-to-tangent map, including off-axis
    // rays and the WGS84 metric. Slant alone is not a sampling-grid budget.
    vec3 axis=normalize(east),perpendicular=normalize(cross(n,axis));
    vec2 a=vec2(dot(east,axis),dot(east,perpendicular));
    vec2 b=vec2(dot(north,axis),dot(north,perpendicular));
    float xx=a.x*a.x+b.x*b.x,yy=a.y*a.y+b.y*b.y,xy=a.x*a.y+b.x*b.y;
    float delta=length(vec2(xx-yy,2.*xy));
    float anisotropy=sqrt((xx+yy+delta)/max(1e-6,xx+yy-delta));
    float anisotropic=smoothstep(1.05,1.25,anisotropy);
    float angle=delta>1e-6?.5*atan(2.*xy,xx-yy):0.;
    vec3 major=axis*cos(angle)+perpendicular*sin(angle),minor=cross(n,major);
    a=vec2(dot(east,major),dot(east,minor));b=vec2(dot(north,major),dot(north,minor));
    float determinant=a.x*b.y-a.y*b.x;
    vec2 rowA=vec2(b.y,-b.x)/determinant,rowB=vec2(-a.y,a.x)/determinant;
    vec2 support=footprint*(abs(a)+abs(b));
    float radial=smoothstep(4.,12.,footprint);
    // Bound the major axis independently: 4 -> 12 -> 36; minor 4 -> 12.
    // No global increase to the near/radial grid or to height march steps.
    vec2 medium=smoothstep(vec2(4.),vec2(12.),support);
    float fine=smoothstep(12.,36.,support.x);
    for(int rule=anisotropic>=1.?1:0;rule<2;rule++){
      bool principal=rule==1;
      int nx=principal?(fine>0.?int(3.*u_columnGrid):medium.x>0.?int(u_columnGrid):4):(radial>0.?int(u_columnGrid):4);
      int ny=principal?(medium.y>0.?int(u_columnGrid):4):nx;
      for(int y=0;y<ny;y++)for(int x=0;x<nx;x++){
        #ifdef CLOUD_DIAGNOSTICS
        cloudWork.y+=1.;
        #endif
        float weight;vec3 offset;
        if(principal){
            float across=columnStrip((float(y)+.5)/float(ny),vec2(a.y,b.y));
            vec2 bounds=vec2(-1e6,1e6);columnStripBounds(across,rowA,bounds);columnStripBounds(across,rowB,bounds);
            float along=mix(bounds.x,bounds.y,(float(x)+.5)/float(nx));
            offset=major*along+minor*across;
            weight=anisotropic*columnRuleWeight(x,nx,medium.x,fine)*columnRuleWeight(y,ny,medium.y,0.);
        }else{
            vec2 uv=(vec2(x,y)+.5)/float(nx)-.5;offset=east*uv.x+north*uv.y;
            weight=(1.-anisotropic)*(radial/float(nx*ny)+(1.-radial)*(nx==4||((x%3)==1&&(y%3)==1)?1./16.:0.));
        }
        vec3 samplePoint=normalize(column+footprint*offset)*(Rg+u_base);
        vec2 weather=cloudWeather(samplePoint,footprint);
        float top=cloudTypeTop(weather.y);farTop+=top*weight;
        if(weather.x<=0.)continue;
        vec3 q=advect(samplePoint);
        float cluster=cloudCluster(q,weather.x,weather.y);
        if(cluster>0.){
        vec3 body=cloudBody(q,weather.x,weather.y,cluster);
        if(farBuildingResponse){
          // Keep the loop structure intact: an inner continue lost the second
          // anisotropy rule on the tested ANGLE driver near its 1.25 endpoint.
          if(body.x>0.)accumulateColumnResponse((1.-weather.x)*.22+(1.-cluster)*.3,weather.y,u_density*u_thickness/3.8*cluster*smoothstep(0.,.2,weather.x)*(farCommonMode?cloudSlant:1.),weight,body);
        }else{
          float bodyTau=body.x*u_density*cloudSlant*farCommonFraction;
          float scale=u_density*u_thickness/3.8*cloudSlant*cluster*smoothstep(0.,.2,weather.x)*farCommonFraction*CLOUD_RESIDUAL_WEIGHT*smoothstep(0.,.5,body.x);
          vec4 m=materialOptics((1.-weather.x)*.22+(1.-cluster)*.3,weather.y,scale);
          m.r=1.-exp(-bodyTau)*(1.-m.r);m.g+=bodyTau;
          farMoments+=vec4(m.r,m.g,m.b*m.r,m.a)*weight;
        }
        }
      }
      if(anisotropic<=0.)break;
    }
    if(farBuildingResponse)return;
    farMoments.b/=max(.0001,farMoments.r);
    // Fit a positive conditional optical-depth distribution to BOTH E[tau]
    // and E[T]. Exponentiating only the conditional mean over-darkens the
    // unresolved light path (the same Jensen error as viewing transmission).
    float area=max(.001,farMoments.a),mean=farMoments.g/area;
    float target=-log(max(.00001,1.-farMoments.r/area));
    float lo=.015625,hi=64.;
    for(int i=0;i<10;i++){
        float k=sqrt(lo*hi);
        if(k*log(1.+mean/k)<target)lo=k;else hi=k;
    }
    farShape=sqrt(lo*hi);
}
void prepareFarResponse(vec3 origin,vec3 direction,vec2 path,float footprint,int count,vec3 sun,vec3 moon,bool moonActive){
    farPathOrigin=origin;farPathDirection=direction;farPath=path;
    farResponseCount=min(FAR_RESPONSE_LIMIT,max(1,count));farPathCurve=1.-smoothstep(10.,250.,path.x);
    farSunDirection=sun;farMoonDirection=moon;
    vec3 anchor=origin+direction*((path.x+path.y)*.5);
    farSunActive=true;farMoonActive=moonActive;
    for(int i=0;i<=FAR_RESPONSE_LIMIT;i++){farResponse[i]=vec4(0);if(i<FAR_RESPONSE_LIMIT){farSunResponse[i]=vec3(0);farMoonResponse[i]=vec3(0);}}
    cloudSlant=1./max(.04,abs(dot(direction,normalize(anchor))));cloudRay=direction;
    farBuildingResponse=true;prepareFarColumns(anchor,footprint);farBuildingResponse=false;
    vec4 end=farResponse[farResponseCount];farMoments=vec4(end.r,end.a,end.g/max(.0001,end.r),end.b);
}
// Frozen common-profile diagnostic uses precisely the same spatial rule/table
// as production. Finite-path production above instead applies each child's top.
vec4 farCommonResponse(vec3 column,float footprint,float fraction){
    farCommonFraction=clamp(fraction,0.,1.);farCommonMode=true;farResponseCount=1;
    farPathOrigin=column;farPathDirection=normalize(column);farPath=vec2(0,1);farPathCurve=0.;
    farSunActive=false;farMoonActive=false;farResponse[0]=vec4(0);farResponse[1]=vec4(0);
    farSunResponse[0]=vec3(0);farMoonResponse[0]=vec3(0);
    farBuildingResponse=true;prepareFarColumns(column,footprint);farBuildingResponse=false;farCommonMode=false;
    vec4 q=farResponse[1];farMoments=vec4(q.r,q.a,q.g/max(.0001,q.r),q.b);
    farCommonFraction=1.;farAnchor=vec3(1e8);return farMoments;
}
float farCloudDensity(vec3 p,float footprint){
    if(u_coverage<=0.||u_density<=0.)return 0.;
    prepareFarColumns(p,footprint);
    float top=farTop,h=(length(p)-Rg-u_base)/(u_thickness*top);
    if(h<=0.||h>=1.||farMoments.r<=0.)return 0.;
    // Unit-integral vertical volume profile. Its column extinction is the
    // preintegrated transmission of many resolved, correlated voxel columns.
    float profile=12.*h*(1.-h)*(1.-h);
    return -log(max(1./65536.,1.-farMoments.r))*profile/(u_thickness*top*cloudSlant);
}
float farCloudLightDepth(vec3 p,vec3 light,float footprint){
    float top=farTop;
    float h=clamp((length(p)-Rg-u_base)/(u_thickness*top),0.,1.),mu=dot(normalize(p),light);
    float below=h*h*(6.-8.*h+3.*h*h);
    // Match the resolved model's finite 1.5 km self-shadow domain. A full slab
    // shadow here changed the illumination law just by zooming out.
    float end=clamp(h+mu*1.5/(u_thickness*top),0.,1.);
    float endBelow=end*end*(6.-8.*end+3.*end*end);
    float fraction=abs(mu)>.005?abs(endBelow-below)/abs(mu):12.*h*(1.-h)*(1.-h)*1.5/(u_thickness*top);
    // Condition on cloudy area before self-shadowing; clear subcolumns have
    // already contributed their transmission to the viewing-ray mixture.
    float conditionalDepth=farMoments.g/max(.02,farMoments.a)/max(1.,cloudSlant);
    return min(32.,conditionalDepth*fraction);
}
float residualCloudMaterial(vec3 p,float footprint,bool coarse,vec2 weather,float cluster){
    float h=(length(p)-Rg-u_base)/u_thickness;
    if(h<=0.||h>=1.||u_coverage<=0.)return 0.;
    vec3 q=advect(p);
    float type=weather.y,top=cloudTypeTop(type);
    h/=top;
    if(h>=1.)return 0.;
    float cover=weather.x;
    if(cover<=0.)return 0.;
    // A vertically coherent mesoscale mask creates genuine sky windows. A
    // different random gap at every altitude still accumulates into overcast.
    if(cluster<=.001)return 0.;
    if(u_voxelReady){
        vec4 volume=voxelShape(p,footprint);
        float field=volume.r-(1.-cover)*.22-(1.-cluster)*.3-pow(h,mix(4.,2.8,type))*.4;
        if(field<=0.)return 0.;
        if(!coarse&&footprint<.8){
            vec4 fine=cellular(q+u_seed*.17-vec3(.3,.7,.1)*u_evolution,1.61,footprint);
            float wisps=1.-abs(2.*fine.a-1.),billows=dot(fine.rgb,vec3(.55,.3,.15));
            float folded=abs(2.*abs(2.*fine.g-1.)-1.);
            float detail=mix(wisps,billows,volume.a);
            detail=mix(detail,mix(1.-pow(folded,3.),folded*folded,volume.a),1.-smoothstep(.015,.12,footprint));
            // Erosion only removes material, preserving the baked distance bound.
            field-=(1.-detail)*u_detail*.28*(1.-smoothstep(.06,.45,field))*(1.-smoothstep(.15,.8,footprint));
        }
        float body=smoothstep(0.,.32+min(.15,footprint*.2),field);
        return body*cluster*smoothstep(0.,.2,cover)*smoothstep(0.,.045,h)*(1.-smoothstep(.9,1.,h))*9.*u_density;
    }
    float shape=0.;
    float lod=1.-smoothstep(.35,3.,footprint);
    vec3 east=normalize(abs(q.z)/length(q)>.9999?vec3(1,0,0):vec3(-q.y,q.x,0));
    vec3 vertical=normalize(q),north=cross(vertical,east);
    // Weather advects as a whole, while wind shear leans the upper cloud and
    // the two noise bands evolve at different rates within that moving weather.
    float shear=clamp(u_windSpeed/80.,0.,1.5)*u_thickness*.55*h*h;
    vec3 warped=q+east*(shear+u_evolution)+north*(u_evolution*.17)+vertical*(u_evolution*.23);
    if(lod>.001){warped+=cloudWarp(q);shape=lobes(warped,footprint)*lod*mix(.45,1.,type);}
    // Coverage must open gaps through the whole column, including its underside.
    // The earlier low threshold filled most cloud bases into a continuous lid.
    float field=cover*.9+shape-.40-(1.-cluster)*.5-pow(h,mix(4.,2.8,type))*.72;
    if(field<=0.)return 0.;
    if(!coarse&&footprint<.8){
        vec3 detail=cellular(warped-east*u_evolution*1.7+u_seed*.17,1.61,footprint).rgb;
        float erosion=dot(1.-detail,vec3(.55,.3,.15));
        field-=erosion*u_detail*.24*(1.-smoothstep(.15,.8,footprint));
    }
    // A finite transition into optically thick droplets, rather than kilometres
    // of dilute fog. The footprint broadens the boundary only when unresolved.
    float boundary=.10+min(.16,footprint*.3);
    float body=smoothstep(0.,boundary,field);
    return body*smoothstep(0.,.045,h)*(1.-smoothstep(.92,1.,h))*7.*u_density;
}
// Shadow taps must use THEIR column's support. Do not mutate resolvedBody:
// it belongs to the observation sample and is still needed by its lighting.
float residualCloudDensity(vec3 p,float footprint,bool coarse){
    float h=(length(p)-Rg-u_base)/u_thickness;
    if(h<=0.||h>=1.||u_coverage<=0.)return 0.;
    vec2 weather=cloudWeather(p,footprint);if(weather.x<=0.)return 0.;
    vec3 column=advect(normalize(p)*(Rg+u_base));
    float cluster=cloudCluster(column,weather.x,weather.y);if(cluster<=.001)return 0.;
    vec3 body=cloudBody(column,weather.x,weather.y,cluster);
    if(body.x<=0.)return 0.;
    return CLOUD_RESIDUAL_WEIGHT*smoothstep(0.,.5,body.x)*residualCloudMaterial(p,footprint,coarse,weather,cluster);
}
float resolvedCloudDensity(vec3 p,float footprint,bool coarse,out vec3 body,out float bodyRho){
    body=vec3(0);bodyRho=0.;
    float h=(length(p)-Rg-u_base)/u_thickness;
    if(h<=0.||h>=1.||u_coverage<=0.)return 0.;
    vec2 weather=cloudWeather(p,footprint);if(weather.x<=0.)return 0.;
    vec3 column=advect(normalize(p)*(Rg+u_base));
    float cluster=cloudCluster(column,weather.x,weather.y);if(cluster<=.001)return 0.;
    body=cloudBody(column,weather.x,weather.y,cluster);
    if(body.x<=0.)return 0.;
    bodyRho=bodyProfileDensity(body,p);
    // The explicit column support gates the voxel population too. It may
    // provide 3D caps above the connected roof, but cannot put independent
    // bricks into a world column whose main body has a genuine through-hole.
    float gate=smoothstep(0.,.5,body.x);
    return bodyRho+CLOUD_RESIDUAL_WEIGHT*gate*residualCloudMaterial(p,footprint,coarse,weather,cluster);
}
float lowCloudDensity(vec3 p,float footprint,bool coarse){
    #ifdef CLOUD_DIAGNOSTICS
    cloudDensityWork.x+=1.;
    #endif
    return resolvedCloudDensity(p,footprint,coarse,resolvedBody,resolvedBodyRho);
}

// A smooth spherical streamfunction organizes curved fibres. Its surface curl
// is the local wind, with shear from the spatially varying potential gradient.
// No longitude frame, normalized zero velocity, or globally stretched X axis.
vec3 highRotate(vec3 p){float c=cos(u_highAngle),s=sin(u_highAngle);return vec3(c*p.x-s*p.y,s*p.x+c*p.y,p.z);}
void highDomain(vec3 p,out vec3 uv,out mat3 J,out float regular){
    vec3 n=normalize(highRotate(p));
    vec3 a=normalize(vec3(.17,.41,.896)),b=normalize(vec3(.91,-.38,.03)),c=normalize(cross(a,b));
    float v=dot(n,b),w=dot(n,c),bend=4.*v+1.1*sin(3.*w);
    float psi=dot(n,a)+.13*sin(bend);
    vec3 gradient=a+.52*cos(bend)*b+.429*cos(bend)*cos(3.*w)*c;
    vec3 surface=gradient-n*dot(n,gradient);
    // The anisotropic domain degenerates continuously at stagnation points;
    // cross-fade to isotropic material there rather than inventing a direction.
    regular=smoothstep(.04,.22,length(surface));
    // Kilometre-scale fallstreak curvature rides the larger jet. Taper its
    // potential (and include that taper's derivative) at stagnation, preserving
    // a continuous wind and the true Jacobian used by the anisotropic filter.
    vec3 ds=4.*b+3.3*cos(3.*w)*c;
    vec3 speedGradient=(-.13*sin(bend)*ds*dot(ds,surface)-1.287*cos(bend)*sin(3.*w)*c*dot(c,surface)-dot(n,gradient)*surface)/max(.0001,length(surface));
    float t=clamp((length(surface)-.04)/.18,0.,1.);
    vec3 regularGradient=speedGradient*(6.*t*(1.-t)/.18);
    float trail=1500.*v+.9*sin(1100.*w);
    psi+=regular*.00008*sin(trail);
    gradient+=regular*.00008*cos(trail)*(1500.*b+990.*cos(1100.*w)*c)+.00008*sin(trail)*regularGradient;
    // Break the transverse texture's periodic spacing without introducing a
    // discontinuous tile rotation. This noncommensurate potential changes
    // spacing and local shear; its full derivative also enters the filter.
    float spacing=6900.*psi+3100.*v+1700.*w;
    gradient+=.000045*(regular*cos(spacing)*(6900.*gradient+3100.*b+1700.*c)+sin(spacing)*regularGradient);
    psi+=regular*.000045*sin(spacing);
    surface=gradient-n*dot(n,gradient);
    // Several-kilometre coherent trails, with gaps along the wind. Stretching
    // these coordinates by 60/37 repeated the same stripes across a whole sky.
    uv=vec3(psi,v/18.,w/13.)*((Rg+u_highBase)/2.1)+u_seed*.37;
    float metric=(Rg+u_highBase)/length(p)/2.1;
    J=transpose(mat3(surface,(b-n*v)/18.,(c-n*w)/13.))*metric;
}
float highProfile(float h){return h<=0.||h>=1.?0.:30.*h*h*(1.-h)*(1.-h);}
// Finite spherical path integral. No 1/mu slab singularity at the limb.
float highProfilePath(vec3 origin,vec3 d,vec2 path){
    float sum=0.,ds=max(0.,path.y-path.x)/8.;
    for(int i=0;i<8;i++)sum+=highProfile((length(origin+d*(path.x+(float(i)+.5)*ds))-Rg-u_highBase)/u_highThickness)*ds/u_highThickness;
    return sum;
}
float highPathScale=1.,highLocalTau=0.;
float highFarWeight(float footprint){return smoothstep(.08,.8,footprint);}
vec4 highTransverseLevel(vec3 uv,float level){
    float size=64./exp2(level),offset=128.-2.*size,x=fract(uv.x)*size-.5;
    float a=mod(floor(x)+size,size),b=mod(a+1.,size);
    return mix(textureLod(u_iceAnisotropic,vec3((offset+a+.5)/127.,uv.yz),0.),textureLod(u_iceAnisotropic,vec3((offset+b+.5)/127.,uv.yz),0.),fract(x));
}
vec4 highTransverse(vec3 uv,float support){
    float lod=clamp(log2(max(1e-6,support)*64.),0.,6.),a=floor(lod);
    // Texture LOD here addresses a MANUAL one-axis mip atlas; the material
    // level is footprint-driven, not locked to the source's base resolution.
    return mix(highTransverseLevel(uv,a),highTransverseLevel(uv,min(6.,a+1.)),fract(lod));
}
vec3 highMaterialAnchor=vec3(1e8);vec4 highCachedMaterial=vec4(0);
float highCachedFootprint=-1.,highCachedStep=-1.;
float highIsotropicSupport(vec3 p,float footprint,float scale){
    vec3 n=normalize(highRotate(p)),r=highRotate(cloudScreenRight),u=highRotate(cloudScreenUp),d=highRotate(cloudRay);
    r-=n*dot(n,r);u-=n*dot(n,u);d-=n*dot(n,d);
    float metric=(Rg+u_highBase)/length(p)/scale;
    return max(footprint*sqrt(dot(r,r)+dot(u,u))*metric,length(d)*cloudStep*.5*metric+cloudStep*cloudStep/(8.*(Rg+u_highBase)*scale));
}
vec4 highMaterial(vec3 p,float footprint){
    vec3 column=normalize(p)*(Rg+u_highBase);
    if(distance(column,highMaterialAnchor)<max(.002,footprint*.05)&&abs(footprint-highCachedFootprint)<max(.0001,footprint*.01)&&abs(cloudStep-highCachedStep)<max(.0001,cloudStep*.01))return highCachedMaterial;
    highMaterialAnchor=column;highCachedFootprint=footprint;highCachedStep=cloudStep;
    vec3 uv;mat3 J;float regular;highDomain(p,uv,J,regular);
    vec3 right=highRotate(cloudScreenRight),up=highRotate(cloudScreenUp),ray=highRotate(cloudRay);
    vec3 dx=J*right*footprint,dy=J*up*footprint,dz=J*ray*cloudStep;
    // Jacobian of the complete anisotropic map, including radial projection.
    // The interval support also includes its small spherical curvature term.
    float curve=cloudStep*cloudStep/(8.*(Rg+u_highBase)*2.1);
    vec3 width=sqrt(dx*dx+dy*dy+dz*dz)+curve;
    float collapsed=smoothstep(.7,1.5,width.x);
    int grid=max(1,int(u_highFilterGrid));float count=float(grid*grid),invGrid=1./float(grid);
    vec4 fibres=vec4(0);
    if(collapsed<1.){
        // Bounded anisotropic quadrature: mip support shrinks with each tap,
        // rather than blurring the long axis at the transverse mip level.
        float support=max(max(abs(dx.x),abs(dy.x))*invGrid,abs(dz.x)*.5)+curve;
        for(int y=0;y<grid;y++)for(int x=0;x<grid;x++)fibres+=highTransverse(uv+dx*((float(x)+.5)*invGrid-.5)+dy*((float(y)+.5)*invGrid-.5),support)/count;
    }
    if(collapsed>0.){
        float lod=max(0.,log2(max(1e-6,max(width.y,width.z)*invGrid)*64.));
        vec4 ribbon=vec4(0);for(int y=0;y<grid;y++)for(int x=0;x<grid;x++)ribbon+=textureLod(u_iceRibbon,uv.yz+dx.yz*((float(x)+.5)*invGrid-.5)+dy.yz*((float(y)+.5)*invGrid-.5),lod)/count;
        fibres=mix(fibres,ribbon,collapsed);
    }
    if(regular<1.){
        vec3 q=normalize(highRotate(p))*(Rg+u_highBase);
        float isoLod=max(0.,log2(max(1e-6,highIsotropicSupport(p,footprint,2.1))*64.));
        fibres=mix(textureLod(u_cirrus,q/2.1+u_seed*.37,isoLod),fibres,regular);
    }
    highCachedMaterial=fibres;return fibres;
}
// Gamma closure conditioned on nonempty area. Fit mean m and measured T(4),
// both filtered AFTER shaping. This preserves holes and avoids exp(-E[tau]).
float highMaterialTransmission(vec4 m,float scale){
    if(m.r<=0.||scale<=0.)return 1.;
    float area=max(m.b,m.r),mean=m.r/max(.00001,area);
    float target=-log(max(.00001,1.-m.g/max(.00001,area)));
    float lo=.03125,hi=128.;
    for(int i=0;i<8;i++){float k=sqrt(lo*hi);if(k*log(1.+mean*4./k)<target)lo=k;else hi=k;}
    float shape=sqrt(lo*hi);
    return 1.-area+area*pow(1.+mean*scale/shape,-shape);
}
float highEnvelope(vec3 p){
    vec3 q=normalize(highRotate(p))*(Rg+u_highBase);
    vec4 weather=textureLod(u_weather,weatherUV(q+vec3(740,-310,570)),0.);
    float region=weather.b*.7+weather.g*.3;
    float threshold=mix(.76,.18,u_highCoverage);
    float bank=smoothstep(threshold-.10,threshold+.10,region)*smoothstep(0.,.08,u_highCoverage);
    return u_highType<.5?bank:mix(bank,1.,u_highCoverage*.7)*smoothstep(0.,.08,u_highCoverage);
}
float highCloudDensity(vec3 p,float footprint){
    highLocalTau=0.;
    if(u_highCoverage<=0.||u_highOpticalDepth<=0.)return 0.;
    float h=(length(p)-Rg-u_highBase)/u_highThickness,profile=highProfile(h);
    if(profile<=0.)return 0.;
    float envelope=highEnvelope(p);if(envelope<=0.)return 0.;
    if(u_highType>.5){
        // Cirrostratus: broad, slowly varying veil; no fibre threshold.
        vec3 q=normalize(highRotate(p))*(Rg+u_highBase);
        float mask=textureLod(u_cirrus,q/183.7+u_seed*.37,max(0.,log2(max(1e-6,highIsotropicSupport(p,footprint,183.7))*64.))).a;
        highLocalTau=u_highOpticalDepth*envelope*mask;
        return highLocalTau*profile/u_highThickness;
    }
    vec4 material=highMaterial(p,footprint);
    highLocalTau=u_highOpticalDepth*envelope*material.r;
    float far=cloudRepresentation==1?0.:cloudRepresentation==2?1.:highFarWeight(footprint);
    if(far<=0.)return highLocalTau*profile/u_highThickness;
    float effective=-log(max(1e-7,highMaterialTransmission(material,u_highOpticalDepth*envelope*highPathScale)))/max(.0001,highPathScale);
    return effective*profile/u_highThickness;
}
float cloudDensity(vec3 p,float footprint,bool coarse){
    if(cloudLayer==1)return highCloudDensity(p,footprint);
    float far=farCloudWeight(footprint);
    if(far>=1.)return farCloudDensity(p,footprint);
    // The caller integrates each representation separately during transition.
    return lowCloudDensity(p,footprint,coarse);
}
