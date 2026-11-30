import 'cesium/Build/Cesium/Widgets/widgets.css';
import './neural-cloud.css';
import {Cartesian3, Math as CesiumMath, PixelDatatype, type Viewer} from 'cesium';
import {createScene} from '../scene/createScene';
import {AtmosphereEffect} from '../effects/hillaire-atmosphere/AtmosphereEffect';
import {CloudComparison} from '../effects/water-clouds/CloudComparison';
import {cloudDefaults, type CloudParameters, type CloudQuality} from '../effects/global-clouds/config';
import type {CloudDebugView} from '../effects/global-clouds/GlobalCloudEffect';
import {webglTrace} from '../../tests/webglTrace';

type Preset={id:string;label:string;height:number;pitch:number;azimuth:number;elevation:number;weather?:Partial<CloudParameters>};
const presets:Preset[]=[
  {id:'front',label:'地面顺光',height:800,pitch:16,azimuth:65,elevation:22},
  {id:'silver',label:'逆光银边',height:800,pitch:16,azimuth:245,elevation:22},
  {id:'twilight',label:'晨昏线',height:800,pitch:9,azimuth:245,elevation:4},
  {id:'flight',label:'万米航线',height:11000,pitch:-44,azimuth:150,elevation:24},
  {id:'transition',label:'近远过渡',height:360000,pitch:-90,azimuth:150,elevation:24},
  {id:'orbit',label:'全球俯视',height:17000000,pitch:-90,azimuth:150,elevation:24},
  {id:'stratus',label:'长距离层云',height:1300,pitch:4,azimuth:245,elevation:3,
    weather:{base:1.6,type:1,coverage:.96,density:1.45,highCoverage:0}},
];

const get=<T extends HTMLElement=HTMLElement>(id:string)=>document.getElementById(id)! as T;
const status=get('status'), sun=get<HTMLInputElement>('sun'), quality=get<HTMLSelectElement>('quality');
const diagnostic=get<HTMLSelectElement>('diagnostic'), analytic=get<HTMLButtonElement>('analytic');
const neural=get<HTMLButtonElement>('neural'), measure=get<HTMLButtonElement>('measure');
const measureAll=get<HTMLButtonElement>('measure-all'), exportButton=get<HTMLButtonElement>('export');
const coarse=get<HTMLInputElement>('coarse'), measureCoarse=get<HTMLButtonElement>('measure-coarse');
const table=get<HTMLTableSectionElement>('timing'), result=get<HTMLOutputElement>('result');
const presetButtons=presets.map(p=>{
  const button=document.createElement('button');
  button.type='button';button.textContent=p.label;button.disabled=true;
  button.setAttribute('aria-pressed','false');get('scenes').append(button);return button;
});
const controls=[analytic,neural,measure,measureAll,measureCoarse,coarse,quality,sun,diagnostic,...presetButtons];
function message(text:string,error=false){
  status.textContent=text;
  status.toggleAttribute('data-error',error);
}

type Timer={count:number;medianMs:number;p95Ms:number};
type Timing={frame:Timer|null;volume:Timer|null};
type Texture={width:number;height:number;_texture:WebGLTexture};
type Readback={width:number;height:number;rgba:Float32Array|Uint8Array};
type Pair={id:string;label:string;resolution:number[];cloudResolution:number[];quality:string;elevation:number;
  a:Timing;b:Timing;maxOpacityDelta:number;changed:number;coverage:number;farOpacity:number;
  before:string;after:string;coarseComparison:boolean;cloudLuminanceRatio:number|null;cloudNrmse:number|null;
  staticMaxDelta?:number;
  transition?:{heightKm:number;meanBlend:number;mixedFraction:number;neuralOverAnalytic:number|null}[];
  sweep?:{angle:number;a:number;b:number}[]};

function readCloud(viewer:Viewer,gl:WebGL2RenderingContext):Readback{
  const stages=viewer.scene.postProcessStages as unknown as {getStageByName:(name:string)=>{outputTexture:Texture;pixelDatatype:number}};
  const stage=stages.getStageByName('global-clouds-volume');
  const {width,height,_texture}=stage.outputTexture;
  const fbo=gl.createFramebuffer();
  if(!fbo)throw new Error('无法建立云通道读回缓冲。');
  const previous=gl.getParameter(gl.READ_FRAMEBUFFER_BINDING);
  gl.bindFramebuffer(gl.READ_FRAMEBUFFER,fbo);
  try{
    gl.framebufferTexture2D(gl.READ_FRAMEBUFFER,gl.COLOR_ATTACHMENT0,gl.TEXTURE_2D,_texture,0);
    const float=stage.pixelDatatype===PixelDatatype.HALF_FLOAT||stage.pixelDatatype===PixelDatatype.FLOAT;
    const rgba=float?new Float32Array(width*height*4):new Uint8Array(width*height*4);
    gl.readPixels(0,0,width,height,gl.RGBA,float?gl.FLOAT:gl.UNSIGNED_BYTE,rgba);
    const error=gl.getError();
    if(error!==gl.NO_ERROR||!rgba.every(Number.isFinite))throw new Error('云通道读回失败，WebGL 错误 '+error);
    return {width,height,rgba};
  }finally{
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER,previous);gl.deleteFramebuffer(fbo);
  }
}

function compact(timer:Timer|null){
  return timer?timer.medianMs.toFixed(2)+' ms':'—';
}

function showPair(pair:Pair){
  get<HTMLImageElement>('before').src=pair.before;
  get<HTMLImageElement>('after').src=pair.after;
  get('before-label').textContent=pair.coarseComparison?'A · 神经 B 精细采样':'A · 原解析';
  get('after-label').textContent=pair.coarseComparison?'B · 神经 B 粗采样':'B · 神经早停';
  get('captures').hidden=false;
  const coverage=pair.coverage?(100*pair.coverage).toFixed(1)+'% 的云通道像素经过 B':'此视图由远景统计分支渲染';
  get('details').textContent=pair.label+' · '+pair.resolution.join('×')+' 浏览器画布 · '+
    pair.cloudResolution.join('×')+' 云通道 · 太阳 '+pair.elevation.toFixed(1)+'° · '+coverage+
    ' · 透明度最大差 '+pair.maxOpacityDelta.toExponential(1);
}

const pairs=new Map<string,Pair>();
let renderer='';
function report(){
  table.replaceChildren();
  for(const pair of pairs.values()){
    const row=table.insertRow();
    const button=document.createElement('button');button.type='button';button.textContent=pair.label;
    button.onclick=()=>showPair(pair);row.insertCell().append(button);
    for(const value of [
      compact(pair.a.frame)+' / '+compact(pair.b.frame),compact(pair.a.volume)+' / '+compact(pair.b.volume),
      (100*pair.coverage).toFixed(1)+'%',(100*pair.farOpacity).toFixed(1)+'%',
    ])row.insertCell().textContent=value;
  }
  const rows=Array.from(pairs.values(),({before,after,...pair})=>pair);
  result.value=JSON.stringify({renderer,rows},null,2);
  exportButton.disabled=!rows.length;
}
exportButton.onclick=()=>{
  const url=URL.createObjectURL(new Blob([result.value],{type:'application/json'}));
  const link=document.createElement('a');link.href=url;link.download='cesium-cloud-ab.json';link.click();
  setTimeout(()=>URL.revokeObjectURL(url),1000);
};

function luminance(buffer:Readback,mask:Readback){
  const {rgba}=buffer, hdr=rgba instanceof Float32Array;
  let sum=0,count=0;
  const decode=(encoded:number)=>{
    if(hdr)return encoded;
    const squared=(encoded/255)**2;
    return squared/Math.max(1e-4,1-squared);
  };
  for(let i=0;i<rgba.length;i+=4){
    if(!mask.rgba[i]&&!mask.rgba[i+1]&&!mask.rgba[i+2])continue;
    sum+=.2126*decode(rgba[i])+.7152*decode(rgba[i+1])+.0722*decode(rgba[i+2]);count++;
  }
  return count?sum/count:0;
}

function cloudDifference(reference:Readback,candidate:Readback){
  const scale=reference.rgba instanceof Float32Array?1:1/255;
  const decode=(x:number)=>scale===1?x:(x*scale)**2/Math.max(1e-4,1-(x*scale)**2);
  const luma=(data:Readback,i:number)=>.2126*decode(data.rgba[i])+.7152*decode(data.rgba[i+1])+.0722*decode(data.rgba[i+2]);
  let a=0,b=0,squared=0,count=0;
  for(let i=0;i<reference.rgba.length;i+=4){
    if(reference.rgba[i+3]*scale<=.2)continue;
    const x=luma(reference,i),y=luma(candidate,i);
    a+=x;b+=y;squared+=(x-y)**2;count++;
  }
  return {cloudLuminanceRatio:a>0?b/a:null,cloudNrmse:a>0?Math.sqrt(squared*count)/a:null};
}

async function mount(){
  const context=HTMLCanvasElement.prototype.getContext;
  let trace:ReturnType<typeof webglTrace>|undefined;
  HTMLCanvasElement.prototype.getContext=function(this:HTMLCanvasElement,...args:Parameters<typeof context>){
    const value=context.apply(this,args);
    if(args[0]==='webgl2'&&value&&!trace)trace=webglTrace(value as WebGL2RenderingContext);
    return value;
  } as typeof context;
  const scene=await createScene(get('cloud-view'),(text,error)=>{if(error)message(text,true);},{showRenderLoopErrors:false})
    .finally(()=>{HTMLCanvasElement.prototype.getContext=context;});
  const {viewer}=scene;
  if(!trace)throw new Error('无法初始化 WebGL2 计时。');
  const instrument=trace;
  const gl=(viewer.scene as unknown as {context:{_gl:WebGL2RenderingContext}}).context._gl;
  const rendererInfo=gl.getExtension('WEBGL_debug_renderer_info');
  renderer=gl.getParameter(rendererInfo?.UNMASKED_RENDERER_WEBGL??gl.RENDERER);
  const gpuTimer=Boolean(gl.getExtension('EXT_disjoint_timer_query_webgl2'));
  get('device').textContent=renderer+(gpuTimer?' · GPU 中位耗时':' · 此浏览器未开放 GPU 计时');
  viewer.scene.preRender.addEventListener(instrument.beforeFrame);
  viewer.scene.postRender.addEventListener(instrument.afterFrame);
  let renderError:unknown;
  const effectContext={viewer,onStatus:(text:string,error?:boolean)=>{if(error)message(text,true);}};
  const atmosphere=new AtmosphereEffect();
  atmosphere.mount(effectContext);
  atmosphere.setClockLinked(false);
  const clouds=new CloudComparison({sunDirection:()=>atmosphere.sunDirection,moonDirection:()=>atmosphere.moonDirection,
    moonFraction:()=>atmosphere.moonLightFraction,transmittance:()=>atmosphere.transmissionTexture,
    atmosphereEnabled:()=>atmosphere.enabled,multipleScattering:()=>atmosphere.multipleScatteringTexture,
    medium:()=>atmosphere.mediumParameters,exposure:()=>atmosphere.parameters.exposure,skyIrradiance:()=>atmosphere.skyIrradianceTexture,
    backgroundStage:atmosphere.radianceStageName,backgroundIsHdr:()=>atmosphere.renderTargetMode==='RGBA16F'});
  clouds.setQuality('low');clouds.setPaused(true);clouds.setMoonLight(0);clouds.mount(effectContext);
  await scene.setMap('natural');
  viewer.useBrowserRecommendedResolution=true;
  viewer.resolutionScale=1;
  viewer.clock.shouldAnimate=false;
  viewer.resize();

  function nextFrame(){
    return new Promise<void>((resolve,reject)=>{
      if(renderError){reject(renderError);return;}
      const done=()=>{remove();failed();clearTimeout(timeout);};
      const remove=viewer.scene.postRender.addEventListener(()=>{done();resolve();});
      const failed=viewer.scene.renderError.addEventListener((_scene:unknown,error:unknown)=>{done();reject(error);});
      const timeout=setTimeout(()=>{done();reject(new Error('Cesium 绘制超时。'));},90000);
      viewer.scene.requestRender();
    });
  }
  async function warm(){await nextFrame();await nextFrame();}
  let current=presets[0];
  let busy=false;
  let activatedNeural=false;
  let recoveredShader=false;
  let retriedViewport=false;
  function resumeAnalytic(){
    // The embedded browser can briefly report a zero drawing buffer while
    // the tab and GPU surface are being restored after a failed draw.
    const deadline=performance.now()+3000;
    function resume(){
      if(viewer.isDestroyed())return;
      if(gl.isContextLost()){
        message('浏览器 GPU 上下文已丢失，请刷新 Demo。',true);
        return;
      }
      viewer.forceResize();
      if(!gl.drawingBufferWidth||!gl.drawingBufferHeight){
        if(performance.now()<deadline)requestAnimationFrame(resume);
        else message('浏览器画布暂不可用，请刷新 Demo。',true);
        return;
      }
      renderError=undefined;
      viewer.useDefaultRenderLoop=true;
      viewer.scene.requestRender();
      message('神经 B 初始化失败，已恢复原解析光照。',true);
    }
    requestAnimationFrame(resume);
  }
  viewer.scene.renderError.addEventListener((_scene:unknown,error:unknown)=>{
    renderError=error;
    message(String(error).split('\n')[0],true);
    // Cesium halts its render loop after this event. Rebuild outside that
    // call stack so the failed program cannot suppress the analytic view.
    queueMicrotask(()=>{
      if(viewer.isDestroyed())return;
      if(gl.isContextLost()){
        message('浏览器 GPU 上下文已丢失，请刷新 Demo。',true);
        return;
      }
      if(!clouds.resetNeuralShader()){
        if(recoveredShader&&!retriedViewport&&/expected (width|height) to be greater than 0/i.test(String(error))){
          retriedViewport=true;
          resumeAnalytic();
        }
        return;
      }
      activatedNeural=false;
      recoveredShader=true;
      retriedViewport=false;
      diagnostic.value='off';
      clouds.setDebugView('off');
      mode(false);
      resumeAnalytic();
    });
  });
  function setSun(angle:number){
    sun.value=String(angle);get('sun-angle').textContent=angle.toFixed(1)+'°';
    atmosphere.updateParameters({azimuth:current.azimuth,elevation:angle});viewer.scene.requestRender();
  }
  async function select(preset:Preset){
    current=preset;
    presetButtons.forEach((button,index)=>button.setAttribute('aria-pressed',String(presets[index]===preset)));
    clouds.updateParameters({...cloudDefaults,coverage:.72,...preset.weather});
    viewer.camera.setView({destination:Cartesian3.fromDegrees(-97.52,35.46,preset.height),
      orientation:{heading:CesiumMath.toRadians(245),pitch:CesiumMath.toRadians(preset.pitch),roll:0}});
    setSun(preset.elevation);
    await clouds.ready;await warm();
    const pair=pairs.get(preset.id)??pairs.get(preset.id+'-coarse');
    if(pair)showPair(pair);else get('captures').hidden=true;
  }
  function mode(value:boolean){
    if(value&&!activatedNeural){
      activatedNeural=true;
      if(!busy)message('首次启用 · 正在编译神经云着色器');
    }
    clouds.setNeuralMS(value);
    analytic.setAttribute('aria-pressed',String(!value));
    neural.setAttribute('aria-pressed',String(value));
    get('view-mode').textContent=value?(coarse.checked?'神经 B · 粗采样':'神经 B · 精细采样'):'原解析光照';
    viewer.scene.requestRender();
  }
  async function timeGpu():Promise<Timing>{
    if(!gpuTimer)return {frame:null,volume:null};
    const frame=await instrument.collect('frame',16,6500) as {gpu:{frame?:Timer};disjoint:number};
    const passes=await instrument.collect('passes',16,6500) as {gpu:{'cloud-volume'?:Timer};disjoint:number};
    const valid=(value:Timer|undefined,disjoint:number)=>value&&value.count>=12&&disjoint===0?value:null;
    return {frame:valid(frame.gpu.frame,frame.disjoint),volume:valid(passes.gpu['cloud-volume'],passes.disjoint)};
  }
  async function capture(){
    const timing=await timeGpu();
    await nextFrame();
    return {timing,buffer:readCloud(viewer,gl),image:viewer.canvas.toDataURL('image/png')};
  }
  async function transitionSweep(){
    const transition=[];
    const destination=Cartesian3.clone(viewer.camera.positionWC);
    const orientation={direction:Cartesian3.clone(viewer.camera.directionWC),up:Cartesian3.clone(viewer.camera.upWC)};
    clouds.setNeuralCoarse(false);
    for(const heightKm of [140,210,310,450,700,900]){
      viewer.camera.setView({destination:Cartesian3.fromDegrees(-97.52,35.46,heightKm*1000),
        orientation:{heading:CesiumMath.toRadians(245),pitch:-Math.PI/2,roll:0}});
      mode(false);await warm();const analytic=readCloud(viewer,gl);
      mode(true);await warm();const neural=readCloud(viewer,gl);
      clouds.setDebugView('neural-blend');await nextFrame();const debug=readCloud(viewer,gl);
      clouds.setDebugView('off');
      const scale=debug.rgba instanceof Float32Array?1:1/255;
      let blend=0,mixed=0,cloudPixels=0;
      for(let i=0;i<debug.rgba.length;i+=4){
        if(neural.rgba[i+3]*scale<=.2)continue;
        blend+=debug.rgba[i]*scale;mixed+=Number(debug.rgba[i+1]>0);cloudPixels++;
      }
      transition.push({heightKm,meanBlend:cloudPixels?blend/cloudPixels:0,mixedFraction:cloudPixels?mixed/cloudPixels:0,
        neuralOverAnalytic:cloudDifference(analytic,neural).cloudLuminanceRatio});
    }
    viewer.camera.setView({destination,orientation});
    return transition;
  }
  async function pair(coarseComparison:boolean){
    const angle=Number(sun.value);
    // Compile once and compare both modes from the same warmed program.
    clouds.setDebugView('off');clouds.setNeuralCoarse(false);mode(true);await warm();
    if(!coarseComparison){mode(false);await warm();}
    const a=await capture();
    mode(true);clouds.setNeuralCoarse(coarseComparison);await warm();
    const b=await capture();
    let changed=0,maxOpacityDelta=0;
    const {width,height,rgba}=b.buffer;
    const scale=rgba instanceof Float32Array?1:1/255;
    if(a.buffer.width!==width||a.buffer.height!==height)throw new Error('测量过程中分辨率发生了变化。');
    for(let i=0;i<rgba.length;i+=4){
      maxOpacityDelta=Math.max(maxOpacityDelta,Math.abs(a.buffer.rgba[i+3]-rgba[i+3])*scale);
      if(rgba[i]!==a.buffer.rgba[i]||rgba[i+1]!==a.buffer.rgba[i+1]||rgba[i+2]!==a.buffer.rgba[i+2])changed++;
    }
    clouds.setDebugView('neural-inputs');await nextFrame();const mask=readCloud(viewer,gl);
    let visible=0;
    for(let i=0;i<mask.rgba.length;i+=4)if(mask.rgba[i]||mask.rgba[i+1]||mask.rgba[i+2])visible++;
    clouds.setDebugView('neural-distance');await nextFrame();const far=readCloud(viewer,gl);
    let farOpacity=0;
    for(let i=2;i<far.rgba.length;i+=4)if(far.rgba[i]>0)farOpacity++;
    clouds.setDebugView('off');
    const row:Pair={id:current.id+(coarseComparison?'-coarse':''),label:current.label+(coarseComparison?' · 粗采样对照':''),resolution:[viewer.canvas.width,viewer.canvas.height],
      cloudResolution:[width,height],quality:clouds.quality,elevation:angle,
      a:a.timing,b:b.timing,maxOpacityDelta,changed:changed/(width*height),coverage:visible/(width*height),
      farOpacity:farOpacity/(width*height),before:a.image,after:b.image,coarseComparison,
      ...cloudDifference(a.buffer,b.buffer)};
    if(coarseComparison&&current.id==='stratus'){
      let delta=0;
      for(let i=0;i<4;i++){
        await nextFrame();
        const clean=readCloud(viewer,gl);
        for(let j=0;j<clean.rgba.length;j++)delta=Math.max(delta,Math.abs(clean.rgba[j]-rgba[j])*scale);
      }
      row.staticMaxDelta=delta;
    }
    if(coarseComparison&&current.id==='transition')row.transition=await transitionSweep();
    if(!coarseComparison&&current.id==='twilight'){
      const sweep=[];
      for(const elevation of [5,3,1,0,-1,-2,-3,-4,-5]){
        setSun(elevation);mode(false);await warm();const a=luminance(readCloud(viewer,gl),mask);
        mode(true);await warm();const b=luminance(readCloud(viewer,gl),mask);
        sweep.push({angle:elevation,a,b});
      }
      setSun(angle);await warm();row.sweep=sweep;
    }
    pairs.set(row.id,row);showPair(row);report();
  }

  async function measurePresets(list:Preset[],reposition:boolean,coarseComparison=false){
    if(busy)return;
    recoveredShader=false;
    busy=true;for(const item of controls)item.disabled=true;
    const savedPreset=current,savedAngle=Number(sun.value),savedMode=clouds.useNeuralMS;
    const input=viewer.scene.screenSpaceCameraController;
    const inputEnabled=input.enableInputs;
    const condition=viewer.scene.requestRenderMode;
    input.enableInputs=false;viewer.scene.requestRenderMode=false;
    document.body.dataset.measure='running';
    try{
      for(const preset of list){
        message('正在测量 '+preset.label+' · A/B');
        if(reposition)await select(preset);
        await pair(coarseComparison);
      }
      if(reposition){await select(savedPreset);setSun(savedAngle);}
      mode(savedMode);clouds.setNeuralCoarse(coarse.checked);clouds.setDebugView(diagnostic.value as CloudDebugView);await warm();
      document.body.dataset.measure='complete';
      message('实测完成 · '+pairs.size+' 个机位');
    }catch(error){
      document.body.dataset.measure='error';
      if(!recoveredShader)message(String(error).split('\n')[0],true);
    }finally{
      input.enableInputs=inputEnabled;viewer.scene.requestRenderMode=condition;
      for(const item of controls)item.disabled=false;busy=false;
    }
  }

  presetButtons.forEach((button,index)=>button.onclick=()=>select(presets[index]).catch(error=>message(String(error),true)));
  analytic.onclick=()=>{if(diagnostic.value!=='off'){diagnostic.value='off';clouds.setDebugView('off');}mode(false);};
  neural.onclick=()=>{
    recoveredShader=false;
    mode(true);
    void nextFrame().then(()=>message('神经 B · 可解析水云')).catch(error=>{
      if(!recoveredShader)message(String(error).split('\n')[0],true);
    });
  };
  sun.oninput=()=>setSun(Number(sun.value));
  quality.onchange=()=>{clouds.setQuality(quality.value as CloudQuality);viewer.scene.requestRender();};
  diagnostic.onchange=()=>{if(diagnostic.value!=='off')mode(true);clouds.setDebugView(diagnostic.value as CloudDebugView);viewer.scene.requestRender();};
  coarse.onchange=()=>{clouds.setNeuralCoarse(coarse.checked);mode(true);};
  measure.onclick=()=>void measurePresets([current],false);
  measureAll.onclick=()=>void measurePresets(presets,true);
  measureCoarse.onclick=()=>void measurePresets([current],false,true);
  await Promise.all([clouds.ready,atmosphere.ready]);
  await select(current);
  viewer.scene.requestRenderMode=true;
  viewer.scene.maximumRenderTimeChange=Infinity;
  for(const item of controls)item.disabled=false;
  message('就绪 · 拖动地球或选择固定机位');
  document.body.dataset.measure='ready';
  window.addEventListener('pagehide',()=>{
    instrument.destroy();clouds.destroy();atmosphere.destroy();viewer.destroy();
  },{once:true});
  const autoRun=new URLSearchParams(location.search).get('measure');
  if(autoRun==='all')void measurePresets(presets,true);
  else if(autoRun==='coarse')void measurePresets(presets.filter(p=>['front','silver','twilight','transition','stratus','orbit'].includes(p.id)),true,true);
  else{
    const selected=presets.find(preset=>preset.id===autoRun);
    if(selected)void measurePresets([selected],true);
  }
}

void mount().catch(error=>{
  document.body.dataset.measure='error';
  message(String(error).split('\n')[0],true);
});
