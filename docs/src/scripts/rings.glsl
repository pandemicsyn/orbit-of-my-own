uniform sampler2D uTile;
uniform vec3 sun;
varying vec3 local;
varying vec3 worldNormal;
float lane(float radius,float a,float b){return smoothstep(a,a+.006,radius)*(1.-smoothstep(b-.006,b,radius));}
void main(){
  float r=length(local);
  vec3 p=normalize(worldNormal)*r;
  float lit=dot(p,sun);
  float shadow=1.;
  if(lit<0.) shadow=smoothstep(.91,1.04,length(p-sun*lit));
  float n=texture2D(uTile,vec2(r*1.8,.82)).r;
  float fine=texture2D(uTile,vec2(r*5.25,.4)).r;
  float wide=texture2D(uTile,vec2(r*.12,.2)).r;
  float optical=lane(r,1.14,1.38)*(.035+n*.07)+lane(r,1.38,1.58)*(.35+n*.28)+
    lane(r,1.58,1.8)*(.54+wide*.42)+lane(r,1.81,1.827)*.46+
    lane(r,1.868,2.053)*(.42+wide*.36)+lane(r,2.063,2.121)*.45+
    lane(r,2.14,2.147)*.5+lane(r,2.18,2.195)*.22;
  optical*=.76+.28*n+.10*fine;
  vec3 hue=mix(vec3(.44,.63,.73),vec3(1.,.91,.76),wide*.59+n*.23);
  hue=mix(hue,vec3(.6,.82,.96),smoothstep(1.87,2.12,r)*.4);
  hue*=.28+shadow*.72;
  gl_FragColor=vec4(hue,optical);
}
