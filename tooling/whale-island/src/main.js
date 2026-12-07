import * as THREE from 'three';
import { OrbitControls } from 'three/examples/jsm/controls/OrbitControls.js';
import { EffectComposer } from 'three/examples/jsm/postprocessing/EffectComposer.js';
import { RenderPass } from 'three/examples/jsm/postprocessing/RenderPass.js';
import { UnrealBloomPass } from 'three/examples/jsm/postprocessing/UnrealBloomPass.js';
import { OutputPass } from 'three/examples/jsm/postprocessing/OutputPass.js';
import { RoomEnvironment } from 'three/examples/jsm/environments/RoomEnvironment.js';
import {
  SCHEMA_VERSION,
  DEFAULT_DNA,
  normalizeDna,
  computeDnaHash,
  randomDna,
  THEME_PRESETS,
  WHALE_PALETTE_PRESETS,
  LAYOUT_LABELS,
  ACCESSORY_LABELS,
} from './dna.js';
import { getTimeOfDayBucket } from './materials.js';
import { buildArchitecture } from './architecture.js';
import { buildPropsAndWhale } from './whale_and_props.js';

const MOOD_RIGS = {
  night: {
    envIntensity: 0.22,
    exposure: 1.05,
    hemiSky: '#6388d9',
    hemiGnd: '#3a261a',
    hemiInt: 0.48,
    keyColor: '#7ca8ff',
    keyPos: [-8.5, 6.2, -1.2],
    keyInt: 1.48,
    fillColor: '#ffbe82',
    fillInt: 0.48,
    moonLampInt: 1.38,
    deskLampInt: 1.32,
    floorLampInt: 1.72,
    starSpotInt: 2.35,
    fairyAmbientInt: 0.64,
    monGlowInt: 0.42,
    rainAmount: 1.0,
    shaftColor: '#6f9eff',
    shaftOpacity: 0.14,
    bulbEmissive: 2.1,
    moonEmissive: 0.92,
    bloomStrength: 0.24,
    bloomThreshold: 0.96,
  },
  sunset: {
    envIntensity: 0.30,
    exposure: 1.03,
    hemiSky: '#ffbe94',
    hemiGnd: '#4c3224',
    hemiInt: 0.56,
    keyColor: '#ff9c54',
    keyPos: [-9.2, 4.2, -0.8],
    keyInt: 2.10,
    fillColor: '#98a6e8',
    fillInt: 0.44,
    moonLampInt: 0.98,
    deskLampInt: 1.05,
    floorLampInt: 1.15,
    starSpotInt: 1.85,
    fairyAmbientInt: 0.48,
    monGlowInt: 0.30,
    rainAmount: 0.0,
    shaftColor: '#ffaa59',
    shaftOpacity: 0.20,
    bulbEmissive: 1.9,
    moonEmissive: 0.85,
    bloomStrength: 0.20,
    bloomThreshold: 0.98,
  },
  morning: {
    envIntensity: 0.32,
    exposure: 0.94,
    hemiSky: '#eef7ff',
    hemiGnd: '#7d664e',
    hemiInt: 0.64,
    keyColor: '#fff5e0',
    keyPos: [-8.0, 8.8, 2.2],
    keyInt: 1.60,
    fillColor: '#b7d7ff',
    fillInt: 0.46,
    moonLampInt: 0.15,
    deskLampInt: 0.22,
    floorLampInt: 0.18,
    starSpotInt: 0.82,
    fairyAmbientInt: 0.08,
    monGlowInt: 0.15,
    rainAmount: 0.0,
    shaftColor: '#fff4d9',
    shaftOpacity: 0.11,
    bulbEmissive: 0.35,
    moonEmissive: 0.25,
    bloomStrength: 0.05,
    bloomThreshold: 1.48,
  },
};

function detectIsMobile() {
  if (typeof navigator === 'undefined') return false;
  const ua = navigator.userAgent || '';
  if (/Android|iPhone|iPad|iPod|HarmonyOS|OpenHarmony|Mobile/i.test(ua)) return true;
  return typeof window !== 'undefined' && window.innerWidth <= 768 && (navigator.maxTouchPoints || 0) > 1;
}

function resolveQualityMode(requested) {
  if (requested === 'high' || requested === 'balanced') return requested;
  return detectIsMobile() ? 'balanced' : 'high';
}

function postBridgeMessage(payload) {
  try {
    if (window.WhaleIslandBridge && typeof window.WhaleIslandBridge.postMessage === 'function') {
      window.WhaleIslandBridge.postMessage(JSON.stringify(payload));
    }
  } catch {
    // Host bridge unavailable in standalone browser mode
  }
}

function disposeObjectTree(root) {
  if (!root) return;
  const disposedGeos = new Set();
  const disposedMats = new Set();
  const disposedTexs = new Set();

  root.traverse((obj) => {
    if (obj.geometry && !disposedGeos.has(obj.geometry)) {
      obj.geometry.dispose();
      disposedGeos.add(obj.geometry);
    }
    if (obj.material) {
      const mats = Array.isArray(obj.material) ? obj.material : [obj.material];
      for (const m of mats) {
        if (!m || disposedMats.has(m)) continue;
        disposedMats.add(m);
        for (const k of ['map', 'bumpMap', 'normalMap', 'roughnessMap', 'metalnessMap', 'emissiveMap', 'alphaMap', 'aoMap']) {
          const tex = m[k];
          if (tex && typeof tex.dispose === 'function' && !disposedTexs.has(tex)) {
            tex.dispose();
            disposedTexs.add(tex);
          }
        }
        if (typeof m.dispose === 'function') m.dispose();
      }
    }
  });
}

function buildPetLines(cfg, timeBucket) {
  const themeLabel = (THEME_PRESETS[cfg.dna.theme] || THEME_PRESETS.cream_studio).labelZh;
  const serialText = cfg.starLit && cfg.serialNo
    ? `第 ${String(cfg.serialNo).padStart(5, '0')} 号鲸屿`
    : '这间鲸屿小屋';

  const byTime = {
    lateNight: [
      '🐋 这么晚还在忙呀，我把台灯调暖了一档，留着热拿铁陪你',
      `✨ ${serialText}的暖灯今晚一直为你亮着哦`,
      '☕ 桌上的心形拿铁还是 68°C 的，写完这段早点休息呀',
    ],
    morning: [
      '🐋 早安呀！窗外刚刚亮起来，今天也要顺顺利利',
      `✨ 欢迎回到${themeLabel}，小鲸鱼已经醒来等你啦`,
      '☕ 新鲜冲好的热拿铁在桌上，慢慢来不着急',
    ],
    afternoon: [
      '🐋 呼噜… 午后晒着柔光打盹最舒服了，要不要歇三分钟？',
      `✨ 在${themeLabel}里陪你度过第 ${cfg.daysTogether} 个温暖的日子`,
      '🍪 桌上有刚烤好的巧克力曲奇，犒劳一下自己吧',
    ],
    evening: [
      '🐋 辛苦一天回来啦，串灯已经提前为你点亮咯',
      `✨ ${serialText}的晚风好温柔，今晚也静静陪着你`,
      '☕ 歇口气喝口热拿铁，剩下的交给我守着吧',
    ],
  };
  return byTime[timeBucket] || byTime.lateNight;
}

export async function mountWhaleIsland(container, initialConfig = {}) {
  const params = new URLSearchParams(window.location.search);
  const isHeadless = params.get('headless') === '1';
  let isEmbeddedMode = initialConfig.embedded === true
    || params.get('embed') === '1'
    || params.get('hud') === '0';

  let qualitySetting = initialConfig.quality || 'auto';
  let activeQuality = isHeadless ? 'high' : resolveQualityMode(qualitySetting);

  let currentConfig = {
    serialNo: initialConfig.serialNo !== undefined ? initialConfig.serialNo : 42,
    handle: initialConfig.handle || 'stargazer',
    daysTogether: Math.max(1, Math.floor(Number(initialConfig.daysTogether ?? initialConfig.days ?? 108) || 1)),
    starLit: initialConfig.starLit !== undefined ? !!initialConfig.starLit : true,
    dna: normalizeDna(initialConfig.dna || DEFAULT_DNA),
  };

  let currentMood = MOOD_RIGS[initialConfig.mood]
    ? initialConfig.mood
    : currentConfig.dna.defaultMood;
  let currentCam = 'overview';
  let simTime = 0;
  let paused = isHeadless;
  let disposed = false;
  let rafId = null;
  let camTween = null;
  let lastInteractionMs = performance.now();
  let lastRenderMs = 0;
  let petQuoteIdx = 0;
  let petComboCount = 0;
  let lastPetMs = 0;

  const w0 = container.clientWidth || window.innerWidth || 800;
  const h0 = container.clientHeight || window.innerHeight || 600;

  const renderer = new THREE.WebGLRenderer({
    antialias: true,
    alpha: true,
    powerPreference: activeQuality === 'balanced' ? 'default' : 'high-performance',
    preserveDrawingBuffer: true,
  });
  const getTargetDpr = () => {
    const dpr = window.devicePixelRatio || 1;
    return activeQuality === 'balanced' ? Math.min(dpr, 1.5) : Math.min(dpr, 2);
  };
  renderer.setPixelRatio(getTargetDpr());
  renderer.setSize(w0, h0);
  renderer.shadowMap.enabled = true;
  renderer.shadowMap.type = THREE.PCFSoftShadowMap;
  renderer.toneMapping = THREE.ACESFilmicToneMapping;
  renderer.toneMappingExposure = 1.05;
  renderer.outputColorSpace = THREE.SRGBColorSpace;
  container.appendChild(renderer.domElement);

  const scene = new THREE.Scene();
  const pmrem = new THREE.PMREMGenerator(renderer);
  const envTarget = pmrem.fromScene(new RoomEnvironment(), 0.04);
  scene.environment = envTarget.texture;
  scene.environmentIntensity = 0.22;
  pmrem.dispose();

  const camera = new THREE.PerspectiveCamera(31, w0 / h0, 0.1, 80);
  const controls = new OrbitControls(camera, renderer.domElement);
  controls.enableDamping = true;
  controls.dampingFactor = 0.065;
  controls.minDistance = 2.4;
  controls.maxDistance = 17.5;
  controls.maxPolarAngle = Math.PI * 0.495;

  // Post-processing with adaptive MSAA (4x desktop / 2x balanced mobile)
  const maxSamples = renderer.capabilities.maxSamples || 0;
  const getSamples = () => {
    const desired = activeQuality === 'balanced' ? 2 : 4;
    return Math.min(desired, maxSamples);
  };

  let composer = null;
  let renderTarget = null;
  let bloomPass = null;
  function buildComposer(width, height) {
    if (composer) composer.dispose();
    if (renderTarget) renderTarget.dispose();
    const pr = renderer.getPixelRatio();
    renderTarget = new THREE.WebGLRenderTarget(
      Math.max(1, Math.floor(width * pr)),
      Math.max(1, Math.floor(height * pr)),
      { type: THREE.HalfFloatType, samples: getSamples() },
    );
    composer = new EffectComposer(renderer, renderTarget);
    composer.addPass(new RenderPass(scene, camera));
    bloomPass = new UnrealBloomPass(new THREE.Vector2(width, height), 0.24, 0.58, 0.96);
    composer.addPass(bloomPass);
    composer.addPass(new OutputPass());
  }
  buildComposer(w0, h0);

  // Soft ground shadow below the wood diorama base
  const gShadowCan = document.createElement('canvas');
  gShadowCan.width = 256; gShadowCan.height = 256;
  const gsCtx = gShadowCan.getContext('2d');
  const gsGrad = gsCtx.createRadialGradient(128, 128, 20, 128, 128, 124);
  gsGrad.addColorStop(0, 'rgba(0,0,0,0.68)');
  gsGrad.addColorStop(0.62, 'rgba(0,0,0,0.30)');
  gsGrad.addColorStop(1, 'rgba(0,0,0,0)');
  gsCtx.fillStyle = gsGrad; gsCtx.fillRect(0, 0, 256, 256);
  const gShadowTex = new THREE.CanvasTexture(gShadowCan);
  const gShadowMesh = new THREE.Mesh(
    new THREE.PlaneGeometry(10.8, 10.8),
    new THREE.MeshBasicMaterial({ map: gShadowTex, transparent: true, depthWrite: false }),
  );
  gShadowMesh.rotation.x = -Math.PI / 2;
  gShadowMesh.position.set(-0.08, -0.585, -0.08);
  scene.add(gShadowMesh);

  // Adaptive Light Rig (positions dynamically follow each layout's anchors!)
  const hemiLight = new THREE.HemisphereLight('#6388d9', '#3a261a', 0.48);
  scene.add(hemiLight);

  const keyLight = new THREE.DirectionalLight('#7ca8ff', 1.48);
  keyLight.position.set(-8.5, 6.2, -1.2);
  keyLight.castShadow = true;
  keyLight.shadow.camera.near = 2;
  keyLight.shadow.camera.far = 24;
  keyLight.shadow.camera.left = -5.2;
  keyLight.shadow.camera.right = 5.2;
  keyLight.shadow.camera.top = 5.2;
  keyLight.shadow.camera.bottom = -4.5;
  keyLight.shadow.bias = -0.00035;
  keyLight.shadow.normalBias = 0.018;
  keyLight.shadow.radius = 2.6;
  scene.add(keyLight);

  const fillLight = new THREE.DirectionalLight('#ffbe82', 0.48);
  fillLight.position.set(6.5, 4.5, 7.5);
  scene.add(fillLight);

  const moonLight = new THREE.PointLight('#ffaa44', 1.38, 4.6, 1.6);
  moonLight.shadow.mapSize.set(512, 512);
  moonLight.shadow.bias = -0.001;
  scene.add(moonLight);

  const deskLight = new THREE.PointLight('#ffb85c', 1.32, 3.8, 1.7);
  deskLight.shadow.mapSize.set(512, 512);
  deskLight.shadow.bias = -0.001;
  scene.add(deskLight);

  const floorLight = new THREE.PointLight('#ffa848', 1.72, 4.8, 1.5);
  scene.add(floorLight);

  const starSpotLight = new THREE.PointLight('#ffd278', 2.35, 3.4, 1.6);
  scene.add(starSpotLight);

  const fairyLight = new THREE.PointLight('#ffbd6b', 0.64, 6.2, 1.6);
  fairyLight.position.set(-0.65, 3.35, -1.75);
  scene.add(fairyLight);

  const monGlowLight = new THREE.PointLight('#52c4ff', 0.42, 2.6, 1.9);
  scene.add(monGlowLight);

  function applyShadowQuality() {
    const keyRes = activeQuality === 'balanced' ? 1024 : 2048;
    if (keyLight.shadow.mapSize.x !== keyRes) {
      keyLight.shadow.mapSize.set(keyRes, keyRes);
      keyLight.shadow.map?.dispose();
      keyLight.shadow.map = null;
    }
    const localShadows = activeQuality === 'high';
    moonLight.castShadow = localShadows;
    deskLight.castShadow = localShadows;
    if (!localShadows) {
      moonLight.shadow.map?.dispose(); moonLight.shadow.map = null;
      deskLight.shadow.map?.dispose(); deskLight.shadow.map = null;
    }
  }
  applyShadowQuality();

  let arch = null;
  let props = null;
  let buildQueue = Promise.resolve();

  function updateHudDom() {
    const theme = THEME_PRESETS[currentConfig.dna.theme] || THEME_PRESETS.cream_studio;
    const whalePal = WHALE_PALETTE_PRESETS[currentConfig.dna.whalePalette] || WHALE_PALETTE_PRESETS.deepy_royal;
    const layoutLbl = (LAYOUT_LABELS[currentConfig.dna.layout] || LAYOUT_LABELS.classic_studio).zh;
    const accLbl = (ACCESSORY_LABELS[currentConfig.dna.whaleAccessory] || ACCESSORY_LABELS.starry_cap).zh;

    const badgeEl = document.getElementById('hudBadgeText');
    if (badgeEl) {
      if (currentConfig.starLit && currentConfig.serialNo) {
        const pad = String(currentConfig.serialNo).padStart(5, '0');
        badgeEl.innerHTML = `🐋 <strong>NO. ${pad} · 第 ${currentConfig.serialNo} 号鲸屿</strong> · @${escapeHtml(currentConfig.handle)}`;
      } else {
        badgeEl.innerHTML = `🐋 <strong>NO. ????? · 鲸屿预览</strong> · 点亮 Star 领取专属编号`;
      }
    }

    const subEl = document.getElementById('hudSubText');
    if (subEl) {
      subEl.textContent = `${theme.labelZh} · ${layoutLbl} · ${whalePal.labelZh} · 拖拽 360° / 点鲸鱼撸一撸 / 点信封拆信`;
    }

    // Update personalized red-wax welcome letter modal copy
    const ltTitle = document.getElementById('letterTitle');
    const ltBody1 = document.getElementById('letterBody1');
    const ltBody2 = document.getElementById('letterBody2');
    const ltFoot = document.getElementById('letterFootTag');
    const handleClean = String(currentConfig.handle || 'stargazer').replace(/^@+/, '');
    if (ltTitle) {
      ltTitle.textContent = currentConfig.starLit && currentConfig.serialNo
        ? `🐋 致第 ${String(currentConfig.serialNo).padStart(5, '0')} 号鲸屿的主人 @${handleClean}`
        : `🐋 致远道而来的旅人 @${handleClean}`;
    }
    if (ltBody1) {
      ltBody1.textContent = currentConfig.starLit && currentConfig.serialNo
        ? `在数字世界的角落，这间第 ${currentConfig.serialNo} 号「${theme.labelZh}」（${layoutLbl}），已经陪你走过第 ${currentConfig.daysTogether} 个日夜。`
        : `在数字世界的角落，留着一间还没刻上你名字的「${theme.labelZh}」。点亮 GitHub Star，即可领取全球唯一顺序编号与永久基因小屋。`;
    }
    if (ltBody2) {
      ltBody2.textContent = `无论什么时候推门回来，桌上都会留着一杯 68°C 的心形热拿铁，戴着${accLbl}的${whalePal.labelZh}小鲸鱼也会一直在暖灯旁边等你回家。`;
    }
    if (ltFoot) {
      ltFoot.textContent = currentConfig.starLit
        ? `★ VERIFIED STARGAZER · DSH-Go`
        : `☆ PREVIEW EDITION · DSH-Go`;
    }

    document.querySelectorAll('[data-mood]').forEach((b) => b.classList.toggle('active', b.dataset.mood === currentMood));
    document.querySelectorAll('[data-cam]').forEach((b) => b.classList.toggle('active', b.dataset.cam === currentCam));
    const starBtn = document.getElementById('btnStar');
    if (starBtn) {
      starBtn.textContent = currentConfig.starLit ? '★ 星章已点亮' : '☆ 素体预览';
    }
  }

  function escapeHtml(str) {
    return String(str).replace(/[&<>"']/g, (m) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[m]));
  }

  function showToast(msg) {
    const el = document.getElementById('toast');
    if (!el) return;
    el.textContent = msg;
    el.classList.add('show');
    clearTimeout(showToast._timer);
    showToast._timer = setTimeout(() => el.classList.remove('show'), 2900);
  }

  function applyMood(moodKey) {
    currentMood = MOOD_RIGS[moodKey] ? moodKey : 'night';
    const rig = MOOD_RIGS[currentMood];
    const theme = THEME_PRESETS[currentConfig.dna.theme] || THEME_PRESETS.cream_studio;

    document.body.style.background = currentMood === 'morning'
      ? theme.bgMorning
      : (currentMood === 'sunset' ? theme.bgSunset : theme.bgNight);

    scene.environmentIntensity = rig.envIntensity;
    renderer.toneMappingExposure = rig.exposure;
    hemiLight.color.set(rig.hemiSky);
    hemiLight.groundColor.set(rig.hemiGnd);
    hemiLight.intensity = rig.hemiInt;
    keyLight.color.set(rig.keyColor);
    keyLight.position.set(...rig.keyPos);
    keyLight.intensity = rig.keyInt;
    fillLight.color.set(rig.fillColor);
    fillLight.intensity = rig.fillInt;
    moonLight.intensity = rig.moonLampInt;
    deskLight.intensity = rig.deskLampInt;
    floorLight.intensity = rig.floorLampInt;
    starSpotLight.intensity = currentConfig.starLit ? rig.starSpotInt : 0.12;
    fairyLight.intensity = rig.fairyAmbientInt;
    monGlowLight.intensity = rig.monGlowInt;

    if (arch) {
      const noRainVista = theme.vista === 'deepsea_ocean' || theme.vista === 'nebula_stars' || theme.vista === 'sakura_hills';
      arch.rainGlassMat.uniforms.uRainAmount.value = noRainVista ? rig.rainAmount * 0.22 : rig.rainAmount;
      arch.shaftMat.uniforms.uColor.value.set(rig.shaftColor);
      arch.shaftMat.uniforms.uOpacity.value = rig.shaftOpacity;
      arch.fairyBulbMat.emissiveIntensity = rig.bulbEmissive;
      arch.lanternGlassMat.emissiveIntensity = rig.bulbEmissive;
      arch.vistaCtrl.redraw(currentMood, simTime);
    }
    if (props) {
      props.moonGlowMat.emissiveIntensity = rig.moonEmissive;
      props.floorLampBulbMat.emissiveIntensity = rig.bulbEmissive;
      props.deskBulbMat.emissiveIntensity = rig.bulbEmissive;
    }
    if (bloomPass) {
      bloomPass.strength = rig.bloomStrength;
      bloomPass.threshold = rig.bloomThreshold;
    }
    updateHudDom();
  }

  function applyCamera(preset, instant = false) {
    const cams = props?.layout?.cameras || {
      overview: { pos: [8.3, 6.08, 8.3], target: [-0.04, 1.32, 0.04], fov: 31 },
    };
    const c = cams[preset] || cams.overview;
    currentCam = cams[preset] ? preset : 'overview';
    lastInteractionMs = performance.now();
    if (instant) {
      camTween = null;
      camera.fov = c.fov;
      camera.updateProjectionMatrix();
      camera.position.set(...c.pos);
      controls.target.set(...c.target);
      controls.update();
    } else {
      camTween = {
        t: 0,
        dur: 0.72,
        fromPos: camera.position.clone(),
        toPos: new THREE.Vector3(...c.pos),
        fromTgt: controls.target.clone(),
        toTgt: new THREE.Vector3(...c.target),
        fromFov: camera.fov,
        toFov: c.fov,
      };
    }
    updateHudDom();
  }

  function setStarLit(lit, playFx = false) {
    currentConfig.starLit = !!lit;
    if (props) props.setStarLit(currentConfig.starLit, currentConfig.serialNo);
    if (arch) {
      arch.updatePlaque({
        serialNo: currentConfig.serialNo,
        handle: currentConfig.handle,
        daysTogether: currentConfig.daysTogether,
        starLit: currentConfig.starLit,
      });
    }
    starSpotLight.intensity = currentConfig.starLit ? MOOD_RIGS[currentMood].starSpotInt : 0.12;
    if (playFx && currentConfig.starLit) {
      playStarUnlockFx();
    }
    updateHudDom();
  }

  function playStarUnlockFx() {
    lastInteractionMs = performance.now();
    if (!currentConfig.starLit) {
      currentConfig.starLit = true;
      if (props) props.setStarLit(true, currentConfig.serialNo);
      if (arch) {
        arch.updatePlaque({
          serialNo: currentConfig.serialNo,
          handle: currentConfig.handle,
          daysTogether: currentConfig.daysTogether,
          starLit: true,
        });
      }
      starSpotLight.intensity = MOOD_RIGS[currentMood].starSpotInt;
      updateHudDom();
    }
    arch?.triggerPlaqueSweep();
    props?.triggerStarUnlockCelebration();
    const msg = currentConfig.serialNo
      ? `★ 欢迎回家，第 ${currentConfig.serialNo} 号鲸屿的主人！`
      : '★ GitHub Star 鎏金星章已点亮！';
    showToast(msg);
    postBridgeMessage({
      type: 'event',
      name: 'star_unlocked',
      serialNo: currentConfig.serialNo,
      dnaHash: computeDnaHash(currentConfig.dna),
    });
  }

  async function rebuildRoom(keepCamera = false) {
    if (disposed) return;

    // Cleanly dispose previous room geometry, materials & textures (0 memory leaks!)
    if (props) {
      props.disposeExtra?.();
      scene.remove(props.root);
      disposeObjectTree(props.root);
      props = null;
    }
    if (arch) {
      scene.remove(arch.root);
      disposeObjectTree(arch.root);
      arch = null;
    }

    arch = buildArchitecture(scene, currentConfig);
    props = await buildPropsAndWhale(scene, arch, currentConfig);

    // Move dynamic lights to exact anchors for this layout
    moonLight.position.set(...props.lightAnchors.moonPos);
    deskLight.position.set(...props.lightAnchors.deskLampPos);
    floorLight.position.set(...props.lightAnchors.floorLampPos);
    starSpotLight.position.set(...props.lightAnchors.starSpotPos);
    monGlowLight.position.set(...props.lightAnchors.monitorPos);

    applyMood(currentMood);
    if (!keepCamera) {
      applyCamera(currentCam, true);
    } else {
      updateHudDom();
    }
    stepFrame(0.016);
  }

  function stepFrame(dt) {
    if (disposed) return;
    if (camTween) {
      camTween.t = Math.min(1, camTween.t + dt / camTween.dur);
      const ease = 1 - Math.pow(1 - camTween.t, 3);
      camera.position.lerpVectors(camTween.fromPos, camTween.toPos, ease);
      controls.target.lerpVectors(camTween.fromTgt, camTween.toTgt, ease);
      camera.fov = THREE.MathUtils.lerp(camTween.fromFov, camTween.toFov, ease);
      camera.updateProjectionMatrix();
      if (camTween.t >= 1) camTween = null;
    }
    controls.update();
    arch?.animate(simTime, dt, currentMood);
    props?.animate(simTime, dt);
    composer.render();
  }

  function handlePetAction() {
    lastInteractionMs = performance.now();
    const now = performance.now();
    if (now - lastPetMs < 2400) {
      petComboCount += 1;
    } else {
      petComboCount = 1;
    }
    lastPetMs = now;

    props?.triggerPet(petComboCount);
    if (petComboCount >= 3) {
      showToast('💖 小鲸鱼开心得吹散了星光泡泡！“最喜欢被你轻轻撸脑袋啦 ✧”');
      postBridgeMessage({ type: 'event', name: 'whale_pet', combo: petComboCount });
      petComboCount = 0;
    } else {
      const lines = buildPetLines(currentConfig, getTimeOfDayBucket());
      showToast(lines[petQuoteIdx++ % lines.length]);
      postBridgeMessage({ type: 'event', name: 'whale_pet', combo: petComboCount });
    }
  }

  function openWelcomeLetter() {
    document.getElementById('letterModal')?.classList.add('open');
    postBridgeMessage({ type: 'event', name: 'letter_open' });
  }

  // Raycast click interactions (whale pet / wax welcome letter / Star shadowbox)
  const raycaster = new THREE.Raycaster();
  const pointerNdc = new THREE.Vector2();
  let downPos = null;
  let dragging = false;

  const onPointerDown = (e) => {
    downPos = { x: e.clientX, y: e.clientY };
    dragging = true;
    lastInteractionMs = performance.now();
  };
  const onPointerMove = () => {
    if (dragging) lastInteractionMs = performance.now();
  };
  const onWheel = () => {
    lastInteractionMs = performance.now();
  };
  const onPointerUp = (e) => {
    dragging = false;
    if (!downPos || !props) return;
    const dist = Math.hypot(e.clientX - downPos.x, e.clientY - downPos.y);
    downPos = null;
    if (dist > 6) return;

    const rect = renderer.domElement.getBoundingClientRect();
    pointerNdc.x = ((e.clientX - rect.left) / rect.width) * 2 - 1;
    pointerNdc.y = -((e.clientY - rect.top) / rect.height) * 2 + 1;
    raycaster.setFromCamera(pointerNdc, camera);
    const hits = raycaster.intersectObjects([props.root, arch.root], true);
    for (const hit of hits) {
      let cur = hit.object;
      while (cur) {
        if (cur.name === 'deepy_whale_plush') {
          handlePetAction();
          return;
        }
        if (cur.name === 'wax_welcome_letter') {
          openWelcomeLetter();
          return;
        }
        if (cur.name === 'star_shadowbox' || cur.name === 'collector_plaque') {
          if (isEmbeddedMode) {
            // In embedded Flutter app mode, never allow locally spoofing an unverified Star unlock
            showToast(currentConfig.starLit
              ? '★ 已认证 GitHub Star 鎏金星章'
              : '☆ 在应用内一键点亮 GitHub Star，即可领取专属编号与星章');
            postBridgeMessage({ type: 'event', name: 'plaque_tap', starLit: currentConfig.starLit });
            return;
          }
          const nextLit = !currentConfig.starLit;
          setStarLit(nextLit, nextLit);
          if (!nextLit) showToast('☆ 已切换为未点星素体预览（点击再次点亮）');
          return;
        }
        cur = cur.parent;
      }
    }
  };

  renderer.domElement.addEventListener('pointerdown', onPointerDown);
  window.addEventListener('pointermove', onPointerMove, { passive: true });
  renderer.domElement.addEventListener('pointerup', onPointerUp);
  renderer.domElement.addEventListener('wheel', onWheel, { passive: true });

  const onResize = () => {
    if (disposed) return;
    const w = container.clientWidth || window.innerWidth || 800;
    const h = container.clientHeight || window.innerHeight || 600;
    camera.aspect = w / h;
    camera.updateProjectionMatrix();
    renderer.setPixelRatio(getTargetDpr());
    renderer.setSize(w, h);
    composer.setSize(w, h);
    lastInteractionMs = performance.now();
  };
  window.addEventListener('resize', onResize);

  // Wire standalone HUD buttons
  const hudCleanups = [];
  const bindClick = (el, fn) => {
    if (!el) return;
    el.addEventListener('click', fn);
    hudCleanups.push(() => el.removeEventListener('click', fn));
  };
  document.querySelectorAll('[data-mood]').forEach((b) => bindClick(b, () => {
    lastInteractionMs = performance.now();
    applyMood(b.dataset.mood);
    stepFrame(0.016);
  }));
  document.querySelectorAll('[data-cam]').forEach((b) => bindClick(b, () => applyCamera(b.dataset.cam, false)));
  bindClick(document.getElementById('btnPet'), handlePetAction);
  bindClick(document.getElementById('btnLetter'), openWelcomeLetter);
  bindClick(document.getElementById('closeLetter'), () => {
    document.getElementById('letterModal')?.classList.remove('open');
  });
  bindClick(document.getElementById('btnStar'), () => {
    const nextLit = !currentConfig.starLit;
    setStarLit(nextLit, nextLit);
    if (!nextLit) showToast('☆ 已切换为未点星素体预览');
  });
  bindClick(document.getElementById('btnRandomize'), () => {
    api.randomizePreview();
  });

  // Main animation loop with mobile-friendly idle 30fps throttling & instant 60fps interaction!
  let prevRafMs = performance.now();
  function animateLoop(nowMs) {
    if (disposed) return;
    rafId = requestAnimationFrame(animateLoop);
    if (paused) return;

    const isActive = dragging || camTween !== null || props?.hasActiveFx() || (nowMs - lastInteractionMs < 1500);
    const minInterval = isActive ? 0 : 33; // 60fps interactive, 30fps idle to prevent phone heat!
    if (nowMs - lastRenderMs < minInterval) return;

    const dt = Math.min(0.05, (nowMs - prevRafMs) / 1000);
    prevRafMs = nowMs;
    lastRenderMs = nowMs;
    simTime += dt;
    stepFrame(dt);
  }

  // Synchronous high-quality WebP snapshot for Flutter static card cache (fallback to PNG if browser lacks WebP)
  function captureWebP(w = 640, h = 460) {
    if (disposed) return '';
    stepFrame(0.001);
    const src = renderer.domElement;
    const out = document.createElement('canvas');
    out.width = Math.max(64, Math.floor(w));
    out.height = Math.max(64, Math.floor(h));
    const ctx = out.getContext('2d');

    // Fill backdrop matching current theme + mood so transparent canvas edges look seamless
    const theme = THEME_PRESETS[currentConfig.dna.theme] || THEME_PRESETS.cream_studio;
    const bgHex = currentMood === 'morning' ? '#9cb9d6' : (currentMood === 'sunset' ? '#241628' : '#0b1224');
    ctx.fillStyle = bgHex;
    ctx.fillRect(0, 0, out.width, out.height);

    // Center-crop / cover fit
    const srcRatio = src.width / Math.max(1, src.height);
    const dstRatio = out.width / out.height;
    let sx = 0, sy = 0, sw = src.width, sh = src.height;
    if (srcRatio > dstRatio) {
      sw = src.height * dstRatio;
      sx = (src.width - sw) * 0.5;
    } else {
      sh = src.width / dstRatio;
      sy = (src.height - sh) * 0.5;
    }
    ctx.drawImage(src, sx, sy, sw, sh, 0, 0, out.width, out.height);

    let dataUrl = out.toDataURL('image/webp', 0.88);
    if (!dataUrl || !dataUrl.startsWith('data:image/webp')) {
      dataUrl = out.toDataURL('image/png');
    }
    return dataUrl;
  }

  function applyConfig(next = {}) {
    buildQueue = buildQueue.then(async () => {
      if (disposed) return null;
      const incoming = next && typeof next === 'object' ? next : {};
      if (incoming.quality) {
        qualitySetting = incoming.quality;
        const resolved = isHeadless ? 'high' : resolveQualityMode(qualitySetting);
        if (resolved !== activeQuality) {
          activeQuality = resolved;
          renderer.setPixelRatio(getTargetDpr());
          applyShadowQuality();
          buildComposer(container.clientWidth || window.innerWidth, container.clientHeight || window.innerHeight);
        }
      }

      const prevLayout = currentConfig.dna.layout;
      const nextDna = incoming.dna ? normalizeDna({ ...currentConfig.dna, ...incoming.dna }) : currentConfig.dna;
      currentConfig = {
        serialNo: incoming.serialNo !== undefined ? incoming.serialNo : currentConfig.serialNo,
        handle: incoming.handle !== undefined ? incoming.handle : currentConfig.handle,
        daysTogether: incoming.daysTogether !== undefined
          ? Math.max(1, Math.floor(Number(incoming.daysTogether) || 1))
          : (incoming.days !== undefined ? Math.max(1, Math.floor(Number(incoming.days) || 1)) : currentConfig.daysTogether),
        starLit: incoming.starLit !== undefined ? !!incoming.starLit : currentConfig.starLit,
        dna: nextDna,
      };
      if (incoming.mood && MOOD_RIGS[incoming.mood]) {
        currentMood = incoming.mood;
      } else if (incoming.dna && incoming.dna.defaultMood && MOOD_RIGS[incoming.dna.defaultMood] && !incoming.mood) {
        currentMood = incoming.dna.defaultMood;
      }

      const keepCam = prevLayout === currentConfig.dna.layout && incoming.resetCamera !== true;
      await rebuildRoom(keepCam);

      if (incoming.playUnlockFx) {
        playStarUnlockFx();
      }
      return {
        schemaVersion: SCHEMA_VERSION,
        serialNo: currentConfig.serialNo,
        starLit: currentConfig.starLit,
        dna: { ...currentConfig.dna },
        dnaHash: computeDnaHash(currentConfig.dna),
        mood: currentMood,
        quality: activeQuality,
      };
    });
    return buildQueue;
  }

  function dispose() {
    if (disposed) return;
    disposed = true;
    api.ready = false;
    if (rafId !== null) {
      cancelAnimationFrame(rafId);
      rafId = null;
    }
    renderer.domElement.removeEventListener('pointerdown', onPointerDown);
    window.removeEventListener('pointermove', onPointerMove);
    renderer.domElement.removeEventListener('pointerup', onPointerUp);
    renderer.domElement.removeEventListener('wheel', onWheel);
    window.removeEventListener('resize', onResize);
    for (const fn of hudCleanups) fn();
    hudCleanups.length = 0;

    if (props) {
      props.disposeExtra?.();
      scene.remove(props.root);
      disposeObjectTree(props.root);
      props = null;
    }
    if (arch) {
      scene.remove(arch.root);
      disposeObjectTree(arch.root);
      arch = null;
    }
    gShadowMesh.geometry.dispose();
    gShadowMesh.material.dispose();
    gShadowTex.dispose();
    envTarget.dispose();
    composer?.dispose();
    renderTarget?.dispose();
    controls.dispose();
    renderer.dispose();
    try {
      renderer.getContext()?.getExtension('WEBGL_lose_context')?.loseContext();
    } catch {
      // Ignore if context already lost
    }
    renderer.domElement.remove();
  }

  let randomSeedCounter = Date.now();
  const api = {
    ready: false,
    applyConfig,
    setMood: (m) => {
      lastInteractionMs = performance.now();
      applyMood(m);
      stepFrame(0.016);
    },
    setCamera: (preset, smooth = false) => {
      applyCamera(preset, !smooth);
      stepFrame(0.016);
    },
    setStarLit: (lit, playFx = false) => {
      buildQueue = buildQueue.then(() => {
        if (disposed) return;
        setStarLit(lit, playFx);
        stepFrame(0.016);
      });
      return buildQueue;
    },
    playStarUnlockFx: () => {
      buildQueue = buildQueue.then(() => {
        if (disposed) return;
        playStarUnlockFx();
        stepFrame(0.016);
      });
      return buildQueue;
    },
    setQuality: (q) => applyConfig({ quality: q }),
    setHudVisible: (visible) => {
      isEmbeddedMode = !visible;
      const el = document.getElementById('hudLayer');
      if (el) el.style.display = visible ? '' : 'none';
    },
    randomizePreview: async () => {
      randomSeedCounter += 7919;
      const next = randomDna(randomSeedCounter);
      const res = await applyConfig({ dna: next, mood: next.defaultMood, resetCamera: true });
      const themeLabel = (THEME_PRESETS[next.theme] || THEME_PRESETS.cream_studio).labelZh;
      const layoutLabel = (LAYOUT_LABELS[next.layout] || LAYOUT_LABELS.classic_studio).zh;
      showToast(`🎲 已漫游到「${themeLabel} · ${layoutLabel}」`);
      postBridgeMessage({
        type: 'preview',
        dna: res.dna,
        dnaHash: res.dnaHash,
        mood: res.mood,
      });
      return res;
    },
    triggerPet: handlePetAction,
    captureWebP,
    renderAt: (t, dt = 0.06) => {
      paused = true;
      simTime = t;
      stepFrame(dt);
    },
    getState: () => ({
      schemaVersion: SCHEMA_VERSION,
      serialNo: currentConfig.serialNo,
      handle: currentConfig.handle,
      daysTogether: currentConfig.daysTogether,
      starLit: currentConfig.starLit,
      dna: { ...currentConfig.dna },
      dnaHash: computeDnaHash(currentConfig.dna),
      mood: currentMood,
      camera: currentCam,
      quality: activeQuality,
      memory: { ...renderer.info.memory },
    }),
    dispose,
  };

  window.__WHALE_API__ = api;

  await rebuildRoom(false);
  api.ready = true;
  rafId = requestAnimationFrame(animateLoop);

  postBridgeMessage({
    type: 'ready',
    schemaVersion: SCHEMA_VERSION,
    quality: activeQuality,
    dna: { ...currentConfig.dna },
    dnaHash: computeDnaHash(currentConfig.dna),
  });

  return api;
}
