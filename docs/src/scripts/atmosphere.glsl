// A noise tile shared by the gas giants. The surface is sampled on the unit
// sphere so a full rotation doesn't reveal a texture seam at the meridian.
uniform sampler2D uTile;
uniform vec3 sun;
uniform vec3 axis;
uniform float clockTime;
uniform float world;
varying vec3 local;
varying vec3 worldNormal;
float noise3(vec3 p){
  vec3 i=floor(p),f=fract(p);
  f=f*f*(3.-2.*f);
  vec2 uv=i.xy+vec2(37.,17.)*i.z+f.xy;
  return mix(texture2D(uTile,(uv+.5)/256.).r,texture2D(uTile,(uv+vec2(37.5,17.5))/256.).r,f.z);
}
float fbm(vec3 p){
  float n=.52*noise3(p);
  n+=.25*noise3(p*2.1);
  n+=.13*noise3(p*4.33);
  n+=.062*noise3(p*8.72);
  n+=.038*noise3(p*17.5);
  return n;
}
float at(float v,float loc,float size){return 1.-smoothstep(0.,size,abs(v-loc));}
void main(){
  vec3 p=normalize(local);
  vec3 n=normalize(worldNormal);
  float lit=dot(n,sun);
  float limb=clamp(1.-n.z,0.,1.);
  vec3 dark=vec3(.009,.022,.045), air=vec3(.23,.7,1.);
  vec3 col;
  if(world>2.5){
    float rock=fbm(p*6.);
    float grit=fbm(p*48.);
    col=mix(vec3(.155,.175,.21),vec3(.91,.925,.9),smoothstep(.08,.89,rock+.47*(grit-.5)));
    if(world<3.5) col*=vec3(1.36,1.,.64);
    air=vec3(.35,.55,.76);
  }else{
    float speed=clockTime*.003;
    float warp=fbm(p*3.+4.);
    float turbulence=fbm(p*16.+warp*6.+speed);
    float wide=p.y+.018*(warp-.5);
    float y=wide+.017*(turbulence-.5);
    float flow=fbm(vec3(p.x*8.,y*140.,p.z*7.)+turbulence*2.);
    float lines=noise3(vec3(y*600.,83.,1.));
    float fleck=noise3(p*410.);
    if(world<.5){
      float bands=.43+.14*cos(37.*y+1.3)+.065*sin(94.*y)+.048*sin(207.*y+1.2);
      bands+=.2*(flow-.5)+.074*(lines-.5)+.04*(fleck-.5);
      bands+=.34*at(y,.025,.18)+.13*at(y,-.30,.084)-.13*at(y,.33,.06);
      col=mix(vec3(.21,.41,.55),vec3(.97,.936,.812),smoothstep(.035,.89,bands));
      col+=.09*vec3(.3,.63,.85)*(1.-abs(y));
      col=mix(col,vec3(.17,.37,.55),smoothstep(.67,1.,abs(y))*.52);
      // Where a ray toward the sun crosses the ring plane, cast the ring shadow.
      float t=-dot(axis,n)/max(.001,dot(axis,sun));
      float r=length(n+t*sun);
      if(t>0.) col*=1.-.56*smoothstep(1.18,1.27,r)*(1.-smoothstep(2.14,2.19,r))*(1.-.72*at(r,1.83,.05));
    }else if(world<1.5){
      float deep=.39+.2*cos(y*13.)+.09*cos(31.*y)+.25*flow+.08*lines;
      col=mix(vec3(.035,.093,.36),vec3(.14,.68,1.),clamp(deep-.4*abs(y),0.,1.));
      float white=smoothstep(.56,.79,flow+.13*lines);
      col+=vec3(.44,.51,.55)*white*(at(y,.36,.026)+at(y,-.313,.018)+at(y,.125,.011));
      col+=vec3(.05,.14,.19)*(warp-.4)+.044*(fleck-.5);
      air=vec3(.195,.62,1.);
    }else{
      y+=.055*(turbulence-.5)+.021*(flow-.5);
      float bands=.5+.28*sin(y*29.3+1.4)+.12*cos(y*42.)+.14*sin(y*74.+1.);
      bands+=.5*(flow-.52)+.13*(lines-.5);
      col=mix(vec3(.54,.19,.09),vec3(1.,.9,.72),smoothstep(.02,.86,bands));
      col=mix(col,vec3(.38,.29,.245),smoothstep(.61,1.,abs(y))*.6);
      col+=.09*(fleck-.5);
      air=vec3(1.,.63,.38);
    }
  }
  float ambient=pow(max(0.,lit),.67);
  float terminator=smoothstep(-.12,.34,lit);
  float horizon=pow(limb,2.3)*(.12+.85*max(0.,lit));
  vec3 outputColor=dark+col*(.026+ambient*.88+.14*terminator);
  outputColor+=air*horizon*(world>2.5?.4:.91);
  outputColor+=vec3(.48,.68,.78)*pow(limb,5.)*max(0.,lit);
  gl_FragColor=vec4(outputColor,1.);
}
