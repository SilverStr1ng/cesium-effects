in vec2 v_textureCoordinates;
#ifndef CLOUD_INTERVAL_COUNT
#define CLOUD_INTERVAL_COUNT 4
#endif
uniform float u_debugView;
uniform bool u_emptySceneDepth;
float debugFootprint=0.,debugPathLength=0.,debugWeather=0.,debugWeatherLength=0.;
float sceneDepth(vec2 uv){
    if(u_emptySceneDepth)return 1.;
    // A reduced-resolution ray rarely hits the exact centre of a full-resolution
    // depth texel. Nearest depth at a different ray cuts holes in orbital clouds.
    vec2 size=vec2(textureSize(depthTexture,0)),pixel=uv*size-.5,base=floor(pixel),f=fract(pixel);
    vec4 z=vec4(texture(depthTexture,(base+vec2(.5,.5))/size).r,
        texture(depthTexture,(base+vec2(1.5,.5))/size).r,
        texture(depthTexture,(base+vec2(.5,1.5))/size).r,
        texture(depthTexture,(base+vec2(1.5,1.5))/size).r);
    float lo=min(min(z.x,z.y),min(z.z,z.w)),hi=max(max(z.x,z.y),max(z.z,z.w));
    if(lo<=0.||hi>=1.||hi-lo>.002)return texture(depthTexture,uv).r;
    return mix(mix(z.x,z.y,f.x),mix(z.z,z.w,f.x),f.y);
}
CloudSegment integrateCloudMedium(vec3 d,vec2 segment){
    CloudSegment result=emptyCloudSegment();
    if(segment.y<=segment.x)return result;
    CloudPhases phases=scatteringPhases(d);
    float jitter=fract(52.9829189*fract(dot(gl_FragCoord.xy,vec2(.06711056,.00583715))));
    float span=segment.y-segment.x;
    #ifdef LAYERED_CLOUDS
    cloudRay=d;
    #endif
    float skipUntil=segment.x,skipFootprint=0.,processedEnd=segment.x;
    int steps=CLOUD_STEPS;
    #ifdef LAYERED_CLOUDS
    if(cloudLayer==1)steps=max(8,int(mix(float(CLOUD_STEPS)*.25,float(CLOUD_STEPS)*.75,smoothstep(20.,120.,span))));
    // One correlated local distribution per finite interval. Child tops and
    // spherical path lengths vary; weather is frozen at the footprint anchor.
    // Long oblique paths through changing weather remain a model limitation.
    bool statistical=cloudLayer==0&&cloudRepresentation==2;
    if(statistical){
        steps=min(FAR_RESPONSE_LIMIT,min(CLOUD_STEPS,max(16,int(ceil(span/max(.5,(segment.x+segment.y)*.5*u_pixelAngle*.5))))));
        prepareFarResponse(u_camera,d,segment,max(.002,(segment.x+segment.y)*.5*u_pixelAngle),steps,u_sun,u_moon,pow(clamp(u_moonFraction,0.,1.),1.6)*u_moonGain>.0001);
    }
    #endif
    // Quadratic distribution preserves nearby detail on long horizon rays.
    float curve=1.-smoothstep(10.,250.,segment.x);
    for(int i=0;i<CLOUD_STEPS;i++){
        if(i>=steps)break;
        float a=float(i)/float(steps),b=float(i+1)/float(steps);
        float t0=segment.x+mix(a,a*a,curve)*span,t1=segment.x+mix(b,b*b,curve)*span;
        float mid=(t0+t1)*.5,footprint=max(.002,mid*u_pixelAngle);
        bool skipDensity=false;
        #ifdef LAYERED_CLOUDS
        // Filter sub-interval detail as well as the screen pixel footprint.
        // This prevents distant fine erosion from becoming static white specks.
        if(cloudLayer==0&&u_voxelReady)footprint=max(footprint,(t1-t0)/float(CLOUD_SUBSTEPS)*.35);
        if(cloudLayer==0&&u_voxelReady&&u_skipVoxels){
            // A later interval may use a wider mip footprint than the one that
            // established this bound. Shrink the reusable empty range first.
            if(t1<=skipUntil-6.*max(0.,footprint-skipFootprint))skipDensity=true;
            else{skipUntil=t0+voxelEmptyDistance(u_camera+d*t0,footprint);skipFootprint=footprint;skipDensity=t1<=skipUntil;}
            // Keep the quadrature of partially occupied intervals unchanged.
            // Only skip entire intervals that have a conservative empty bound.
        }
        #endif
        #ifdef LAYERED_CLOUDS
        // Cirrus filters extinction with the ray derivative in its anisotropic
        // domain. Passing a scalar interval footprint here erased long strands.
        cloudStep=cloudLayer==1?t1-t0:0.;
        #endif
        // Integrate each interval completely: a zero midpoint is not proof that
        // its edges are empty, especially at a sharp cloud silhouette.
        {
            float count=clamp(ceil((t1-t0)/max(.045,footprint)),1.,float(CLOUD_SUBSTEPS));
            if(skipDensity)count=1.;
            #ifdef LAYERED_CLOUDS
            if(cloudLayer==1||statistical)count=1.;
            #endif
            float ds=(t1-t0)/count;
            for(int s=0;s<CLOUD_SUBSTEPS;s++){
                if(float(s)>=count)break;
                float offset=jitter;
                // Decorrelate along the ray as well as across pixels: one repeated
                // offset for every interval creates visible contour bands.
                offset=fract(jitter+float(i)*.61803399+float(s)*.41421356);
                #ifdef LAYERED_CLOUDS
                if(cloudLayer==0&&u_voxelReady){
                    // Independent stable samples break curved bands during
                    // close fly-through. A linear interval offset remains too
                    // correlated across the same voxel silhouette.
                    uint hash=uint(gl_FragCoord.x)*1973u+uint(gl_FragCoord.y)*9277u+uint(i*17+s)*26699u;
                    hash=(hash^(hash>>16u))*2246822519u;
                    hash=(hash^(hash>>13u))*3266489917u;hash^=hash>>16u;
                    offset=float(hash&16777215u)/16777216.;
                }
                // The shallow ice medium is smooth and prefiltered; midpoint
                // quadrature avoids projecting screen-space jitter into wisps.
                if(cloudLayer==1||statistical)offset=.5;
                #endif
                float t=t0+(float(s)+.05+offset*.9)*ds;
                vec3 p=u_camera+d*t;
                #ifdef LAYERED_CLOUDS
                cloudSlant=1./max(.04,abs(dot(d,normalize(p))));
                debugFootprint=max(debugFootprint,footprint);
                if(cloudLayer==0){
                    if(u_debugView==3.){debugWeather+=cloudWeather(p,footprint).x*ds;debugWeatherLength+=ds;}
                }
                #endif
                float rho=0.;
                #ifdef LAYERED_CLOUDS
                if(statistical){
                    // Conditional increments telescope to Q(end)/Q(start).
                    // Never multiply independently averaged small-segment T.
                    float before=max(1e-7,1.-farResponse[i].r),after=max(1e-7,1.-farResponse[i+1].r);
                    rho=max(0.,-log(after/before))/ds;
                }else
                #endif
                if(!skipDensity){
                    #ifdef LAYERED_CLOUDS
                    // The statistical branch was completed above. Keeping its
                    // footprint builder out of this call graph prevents ANGLE
                    // from inlining it again inside every height/substep body.
                    rho=cloudLayer==0?lowCloudDensity(p,footprint,false):highCloudDensity(p,footprint);
                    #else
                    rho=cloudDensity(p,footprint,false);
                    #endif
                }
                vec3 source=vec3(0),airSource=vec3(0),airExtinction=vec3(0);
                if(rho>1e-7){
                    #ifdef LAYERED_CLOUDS
                    if(statistical)source=cloudSource(farResponseIllumination(p,i,phases));else
                    #endif
                    #ifdef CLOUD_NEURAL_MS
                    if(u_useNeuralMS&&cloudLayer==0&&rho>1e-4)
                        source=cloudSource(neuralCloudIllumination(p,d,rho,footprint,
                            fract(offset+.318309887),phases,u_debugView));else
                    #endif
                    #ifdef CLOUD_RESOLVED_LIGHTING
                    source=cloudSource(resolvedIllumination(p,rho,footprint,phases));
                    #else
                    source=cloudSource(illumination(p,rho,footprint,phases));
                    #endif
                }
                if(u_atmosphere)atmosphereSource(p,d,u_sun,airSource,airExtinction);
                cloudTransportStep(result,airSource,airExtinction,rho,source,ds);
                processedEnd=t0+float(s+1)*ds;
                if(result.cloudT<.005&&u_debugView==0.)break;
            }
        }
        if(result.cloudT<.005&&u_debugView==0.)break;
    }
    #ifdef CLOUD_DIAGNOSTICS
    if(result.cloudT<.005&&processedEnd<segment.y)cloudDensityWork.z+=1.;
    #endif
    // Preserve the complete clear-air segment even when cloud opacity permits
    // early exit. Its background subtraction must refer to the same endpoints.
    if(u_atmosphere&&processedEnd<segment.y){
        vec3 tailL,tailT;integrateAtmosphere(u_camera+d*processedEnd,d,segment.y-processedEnd,8,tailL,tailT);
        result.L+=result.T*tailL;result.T*=tailT;
        result.airL+=result.airT*tailL;result.airT*=tailT;
    }
    return result;
}
CloudSegment integrateCloud(vec3 d,vec2 segment){
    if(segment.y<=segment.x)return emptyCloudSegment();
    debugPathLength+=segment.y-segment.x;
    #ifdef LAYERED_CLOUDS
    if(cloudLayer==1)highPathScale=max(.0001,highProfilePath(u_camera,d,segment));
    if((cloudLayer==0&&u_opticsReady)||(cloudLayer==1&&u_highType<.5)){
        float footprint=max(.002,(segment.x+segment.y)*.5*u_pixelAngle);
        float blend=cloudLayer==0?farCloudWeight(footprint):highFarWeight(footprint);
        #ifdef CLOUD_NEURAL_MS
        if(u_debugView==13.&&cloudLayer==0)
            neuralBlendDebug=max(neuralBlendDebug,vec2(blend,float(blend>0.&&blend<1.)));
        #endif
        CloudSegment nearCloud=emptyCloudSegment(),farCloud=emptyCloudSegment();
        // One call site also keeps the large march body from being duplicated
        // by ANGLE. The uniform-driven start keeps this tiny loop dynamic.
        // Keep the default beside its use: standalone shader probes import
        // the integration functions without the full-screen entry declarations.
        #ifndef CLOUD_REPRESENTATION_COUNT
        #define CLOUD_REPRESENTATION_COUNT 2
        #endif
        for(int mode=blend>=1.?2:1;mode<=CLOUD_REPRESENTATION_COUNT;mode++){
            #ifdef CLOUD_DIAGNOSTICS
            cloudBranchWork[mode-1]+=1.;
            #endif
            cloudRepresentation=mode;farAnchor=vec3(1e8);
            CloudSegment part=integrateCloudMedium(d,segment);
            if(mode==1)nearCloud=part;else farCloud=part;
            if(blend<=0.)break;
        }
        cloudRepresentation=0;
        // Convex mixture of the same cloud segment, in premultiplied linear L/T.
        // Integrating mixed rho would take a geometric mean of T and add mass.
        return mixCloudSegments(nearCloud,farCloud,blend);
    }
    #endif
    return integrateCloudMedium(d,segment);
}
void integrateCloudInterval(vec3 d,vec2 segment,inout vec4 acc,inout vec3 airL,inout vec3 airT,inout float cursor){
    if(segment.y<=segment.x)return;
    if(u_atmosphere&&segment.x>cursor){
        vec3 gapL,gapT;integrateAtmosphere(u_camera+d*cursor,d,segment.x-cursor,8,gapL,gapT);
        airL+=airT*gapL;airT*=gapT;
    }
    CloudSegment local=integrateCloud(d,segment);
    appendCloudSegment(local,acc,airL,airT);cursor=segment.y;
}
void main(){
    vec4 eye=czm_inverseProjection*vec4(v_textureCoordinates*2.-1.,1,1);
    vec3 wc=mat3(czm_inverseView)*normalize(eye.xyz),scaled=wc*vec3(1,1,1.00336409),d=normalize(scaled);
    #ifdef LAYERED_CLOUDS
    cloudScreenRight=mat3(czm_inverseView)*vec3(1,0,0)*vec3(1,1,1.00336409);
    cloudScreenUp=mat3(czm_inverseView)*vec3(0,1,0)*vec3(1,1,1.00336409);
    #endif
    float maximum=1e8,depth=sceneDepth(v_textureCoordinates);
    if(depth>0.&&depth<1.){vec4 hit=czm_windowToEyeCoordinates(v_textureCoordinates*czm_viewport.zw+czm_viewport.xy,depth);maximum=atmosphereRayDistance(wc,length(hit.xyz/hit.w));}
    vec2 ground=sphere(u_camera,d,Rg);
    if(ground.x>0.)maximum=min(maximum,ground.x);
    vec4 acc=vec4(0);vec3 airL=vec3(0),airT=vec3(1);float cursor=0.;
    #ifdef LAYERED_CLOUDS
    vec2 intervals[4];int layers[4];
    cloudIntervals(u_camera,d,maximum,intervals,layers);
    for(int i=0;i<CLOUD_INTERVAL_COUNT;i++){
        cloudLayer=layers[i];integrateCloudInterval(d,intervals[i],acc,airL,airT,cursor);
        if(acc.a>.995&&u_debugView==0.)break;
    }
    #else
    vec2 outer=sphere(u_camera,d,Rg+u_base+u_thickness);outer=vec2(max(0.,outer.x),min(maximum,outer.y));
    if(outer.y>outer.x){
        vec2 inner=sphere(u_camera,d,Rg+u_base);
        if(inner.y<=outer.x||inner.x>=outer.y)integrateCloudInterval(d,outer,acc,airL,airT,cursor);
        else{integrateCloudInterval(d,vec2(outer.x,min(outer.y,inner.x)),acc,airL,airT,cursor);if(acc.a<.995)integrateCloudInterval(d,vec2(max(outer.x,inner.y),outer.y),acc,airL,airT,cursor);}
    }
    #endif
    #ifdef CLOUD_DIAGNOSTICS
    if(u_debugView==8.){out_FragColor=cloudWork;return;}
    if(u_debugView==9.){out_FragColor=vec4(cloudCacheMiss,0);return;}
    if(u_debugView==10.){out_FragColor=vec4(cloudBranchWork,0,0);return;}
    #endif
    if(u_debugView>0.){
        #ifdef CLOUD_NEURAL_MS
        if(u_debugView==13.){
            out_FragColor=vec4(neuralBlendDebug,0.,1.);
            return;
        }
        if(u_debugView==11.||u_debugView==12.){
            out_FragColor=vec4(clamp(neuralDebugSum/max(1e-6,neuralDebugWeight),0.,1.),1);
            return;
        }
        #endif
        float value=0.;vec3 color=vec3(0);
        if(u_debugView==1.)value=log2(1.+debugFootprint)/6.;
        if(u_debugView==3.)value=debugWeather/max(.0001,debugWeatherLength);
        // A mixed segment has no unique microscopic rho. Display its final
        // equivalent extinction (-ln T / clipped cloud-path km), not the max
        // of two underlying fields or their average density.
        if(u_debugView==4.)value=log2(1.-log(max(1e-7,1.-acc.a))/max(.001,debugPathLength))/log2(10.);
        // Effective ray tau after the L/T mixture, including both cloud shells.
        if(u_debugView==5.)value=-log(max(1e-7,1.-acc.a))/16.;
        if(u_debugView==6.){out_FragColor=vec4(vec3(1.-acc.a),1);return;}
        color=clamp(vec3(1.5-abs(4.*value-3.),1.5-abs(4.*value-2.),1.5-abs(4.*value-1.)),0.,1.);
        #ifdef LAYERED_CLOUDS
        if(u_debugView==2.)color=vec3(max(0.,debugMipA)/7.,max(0.,debugMipB)/7.,debugMipA<0.&&debugMipB<0.?1.:0.);
        if(u_debugView==7.)color=vec3(farMoments.a);
        #endif
        if(debugFootprint==0.)color=vec3(0);
        out_FragColor=vec4(color,1);return;
    }
    // Linear half-float where supported; encoded RGBA8 is the portable fallback.
    out_FragColor=vec4(storeCloudRadiance(acc.rgb),acc.a);
}
