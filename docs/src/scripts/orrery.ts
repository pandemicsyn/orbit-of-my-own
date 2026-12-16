import {
  AdditiveBlending,
  BackSide,
  BufferGeometry,
  DataTexture,
  DoubleSide,
  Float32BufferAttribute,
  Group,
  LinearFilter,
  LineBasicMaterial,
  LineLoop,
  Mesh,
  OrthographicCamera,
  Points,
  PointsMaterial,
  RedFormat,
  RepeatWrapping,
  RingGeometry,
  Scene,
  ShaderMaterial,
  SphereGeometry,
  Vector3,
  WebGLRenderer,
} from 'three';
import atmosphere from './atmosphere.glsl?raw';
import rings from './rings.glsl?raw';

const vertex = `
  varying vec3 local;
  varying vec3 worldNormal;
  void main(){
    local=position;
    worldNormal=mat3(modelMatrix)*position;
    gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.);
  }`;

export function mountAtlas(canvas: HTMLCanvasElement, updateMotion: (paused: boolean) => void) {
  const host = canvas.parentElement!;
  const renderer = new WebGLRenderer({
    canvas,
    alpha: true,
    antialias: true,
    powerPreference: 'low-power',
  });
  const camera = new OrthographicCamera(-2, 2, 1, -1, 0.1, 42);
  camera.position.z = 10;
  const scene = new Scene();
  const frame = new Group();
  const planet = new Group();
  scene.add(frame);
  frame.add(planet);

  let seed = 329512;
  function random() {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    return seed / 4294967296;
  }
  const tile = new DataTexture(
    Uint8Array.from({ length: 256 * 256 }, () => random() * 256),
    256,
    256,
    RedFormat,
  );
  tile.wrapS = tile.wrapT = RepeatWrapping;
  tile.minFilter = tile.magFilter = LinearFilter;
  tile.needsUpdate = true;
  const uniforms = {
    uTile: { value: tile },
    sun: { value: new Vector3(-0.9, 0.72, 0.24).normalize() },
    axis: { value: new Vector3() },
    clockTime: { value: 0 },
    world: { value: 0 },
  };
  const globe = new SphereGeometry(1, 144, 96);
  const giant = new Mesh(
    globe,
    new ShaderMaterial({ uniforms, vertexShader: vertex, fragmentShader: atmosphere }),
  );
  planet.add(giant);
  const shell = new Mesh(
    globe,
    new ShaderMaterial({
      uniforms,
      vertexShader: vertex,
      side: BackSide,
      depthWrite: false,
      blending: AdditiveBlending,
      transparent: true,
      fragmentShader: `
    varying vec3 worldNormal;uniform vec3 sun;uniform float world;
    void main(){
      vec3 n=normalize(worldNormal);
      float falloff=pow(smoothstep(.01,.37,abs(n.z)),3.);
      vec3 color=world<1.5?vec3(.2,.59,.91):vec3(.98,.5,.22);
      gl_FragColor=vec4(color,falloff*(.12+max(0.,dot(n,sun))*.67));
    }`,
    }),
  );
  shell.scale.setScalar(1.075);
  planet.add(shell);
  const disc = new Mesh(
    new RingGeometry(1.14, 2.2, 400),
    new ShaderMaterial({
      uniforms,
      vertexShader: vertex,
      fragmentShader: rings,
      side: DoubleSide,
      transparent: true,
      depthWrite: false,
    }),
  );
  disc.rotation.x = -Math.PI / 2;
  planet.add(disc);
  const moon = new Mesh(
    globe,
    new ShaderMaterial({
      uniforms: { ...uniforms, world: { value: 3 } },
      vertexShader: vertex,
      fragmentShader: atmosphere,
    }),
  );
  frame.add(moon);
  const route = new Group();
  const orbitMaterial = new LineBasicMaterial({
    color: 0x8ee9eb,
    transparent: true,
    opacity: 0.27,
    depthWrite: false,
  });
  const trace = new LineLoop(
    new BufferGeometry().setFromPoints(
      Array.from({ length: 512 }, (_, i) => {
        const a = (i * Math.PI) / 256;
        return new Vector3(Math.cos(a) * 2.32, 0, Math.sin(a) * 2.32);
      }),
    ),
    orbitMaterial,
  );
  const marker = new Mesh(
    new SphereGeometry(0.0105, 12, 10),
    new ShaderMaterial({ fragmentShader: 'void main(){gl_FragColor=vec4(.56,1.,.94,1.);}' }),
  );
  route.add(trace, marker);
  frame.add(route);
  const stars = new Group();
  scene.add(stars);
  for (const [count, opacity, size] of [
    [2400, 0.36, 1],
    [720, 0.5, 1.32],
    [160, 0.68, 1.65],
    [16, 0.96, 2.2],
  ]) {
    const positions: number[] = [];
    for (let i = 0; i < count; i++)
      positions.push(random() * 8 - 4, random() * 3.6 - 1.8, -4 - random() * 4);
    const geometry = new BufferGeometry();
    geometry.setAttribute('position', new Float32BufferAttribute(positions, 3));
    stars.add(
      new Points(
        geometry,
        new PointsMaterial({
          color: 0xc4e2ff,
          opacity,
          transparent: true,
          size,
          sizeAttenuation: false,
          depthWrite: false,
        }),
      ),
    );
  }

  const media = matchMedia('(prefers-reduced-motion: reduce)');
  const tilts = [0.36, -0.41, 0.17];
  let active = 0,
    visible = true,
    paused = media.matches,
    raf = 0,
    prev = 0,
    elapsed = 0;
  let x = 0,
    y = 0,
    targetX = 0,
    targetY = 0,
    radius = 1,
    transition = 1;
  function layout() {
    const { clientWidth: w, clientHeight: h } = host;
    if (!w || !h) return;
    renderer.setPixelRatio(Math.min(devicePixelRatio, 1.6, 2100 / w));
    renderer.setSize(w, h, false);
    camera.right = w / h;
    camera.left = -w / h;
    camera.updateProjectionMatrix();
    const small = w <= 740;
    radius = Math.min(small ? 0.63 : 0.65, (w / h) * (small ? 0.49 : 0.41));
    frame.position.set(((small ? 0.15 : 0.52) * w) / h, small ? 0.05 : 0.085, 0);
    draw();
  }
  function draw() {
    const zoom = (active === 0 ? 1 : 1.13) * (1 - 0.13 * Math.pow(1 - transition, 3));
    frame.scale.setScalar(radius * zoom);
    planet.rotation.set(0.27 + y * 0.1, 0, tilts[active] + x * 0.04, 'ZXY');
    uniforms.axis.value.set(0, 1, 0).applyQuaternion(planet.quaternion);
    uniforms.clockTime.value = elapsed;
    giant.rotation.y = elapsed * 0.032 + x * 0.12;
    moon.position.set(-0.83 + Math.sin(elapsed * 0.041) * 0.075 + x * 0.04, -0.69 + y * 0.028, 1.72);
    moon.scale.setScalar(active === 0 ? 0.091 : 0.066);
    moon.rotation.y = elapsed * 0.083;
    route.rotation.set(0.35 + y * 0.045, 0, -0.24 + x * 0.04, 'ZXY');
    const a = 2.15 + elapsed * 0.054;
    marker.position.set(Math.cos(a) * 2.32, 0, Math.sin(a) * 2.32);
    stars.rotation.z = elapsed * 0.0008;
    stars.position.set(x * 0.018, y * 0.017, 0);
    renderer.render(scene, camera);
  }
  function tick(time: number) {
    raf = 0;
    if (paused || !visible || document.hidden) return;
    if (!prev || time - prev >= 1000 / 30 - 1) {
      const dt = prev ? Math.min(0.09, (time - prev) / 1000) : 0;
      prev = time;
      elapsed += dt;
      x += (targetX - x) * dt * 3;
      y += (targetY - y) * dt * 3;
      transition = Math.min(1, transition + dt * 1.7);
      draw();
    }
    raf = requestAnimationFrame(tick);
  }
  function sync() {
    cancelAnimationFrame(raf);
    prev = 0;
    if (!paused && visible && !document.hidden) raf = requestAnimationFrame(tick);
  }
  function select(id: number) {
    if (id === active) return;
    active = id;
    uniforms.world.value = id;
    moon.material.uniforms.world.value = id === 0 ? 3 : 4;
    disc.visible = id === 0;
    transition = paused ? 1 : 0;
    draw();
  }
  function setPaused(state: boolean) {
    paused = state;
    updateMotion(paused);
    transition = 1;
    draw();
    sync();
  }
  const resize = new ResizeObserver(layout);
  resize.observe(host);
  const view = new IntersectionObserver((entries) => {
    visible = entries[0].isIntersecting;
    sync();
  });
  view.observe(host);
  const events = new AbortController();
  const opts = { signal: events.signal };
  document.addEventListener('visibilitychange', sync, opts);
  media.addEventListener('change', () => setPaused(media.matches), opts);
  host.closest('section')?.addEventListener(
    'pointermove',
    (e) => {
      if (paused || e.pointerType !== 'mouse') return;
      const rect = host.getBoundingClientRect();
      targetX = (e.clientX - rect.left) / rect.width - 0.5;
      targetY = (e.clientY - rect.top) / rect.height - 0.5;
    },
    opts,
  );
  canvas.addEventListener(
    'webglcontextlost',
    () => {
      host.removeAttribute('data-ready');
      visible = false;
      sync();
    },
    opts,
  );
  canvas.addEventListener(
    'webglcontextrestored',
    () => {
      layout();
      host.dataset.ready = '';
      visible = true;
      sync();
    },
    opts,
  );
  window.addEventListener(
    'pagehide',
    (e) => {
      if (e.persisted) return;
      cancelAnimationFrame(raf);
      resize.disconnect();
      view.disconnect();
      events.abort();
      scene.traverse((o) => {
        if (o instanceof Mesh || o instanceof LineLoop || o instanceof Points) {
          o.geometry.dispose();
          o.material.dispose();
        }
      });
      tile.dispose();
      renderer.dispose();
    },
    opts,
  );
  layout();
  updateMotion(paused);
  sync();
  host.dataset.ready = '';
  return { select, toggle: () => setPaused(!paused) };
}
