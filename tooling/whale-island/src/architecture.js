import * as THREE from 'three';
import { RoundedBoxGeometry } from 'three/examples/jsm/geometries/RoundedBoxGeometry.js';
import { THEME_PRESETS } from './dna.js';
import {
  createHerringboneFloorMaterial,
  createWoodMaterial,
  createPlasterWallMaterial,
  createPlaqueTextures,
  createPlaqueSheenMaterial,
  createRainGlassMaterial,
  createLightShaftMaterial,
  createWindowVista,
  makeCanvas,
} from './materials.js';

export function buildStarFacetedGeometry(outerR = 0.28, innerR = 0.125, depth = 0.08) {
  const verts = [];
  const pts = [];
  for (let i = 0; i < 10; i++) {
    const ang = Math.PI / 2 + (i * Math.PI) / 5;
    const r = i % 2 === 0 ? outerR : innerR;
    pts.push([Math.cos(ang) * r, Math.sin(ang) * r]);
  }
  const frontApex = [0, 0, depth];
  const backApex = [0, 0, -depth * 0.4];
  for (let i = 0; i < 10; i++) {
    const a = pts[i];
    const b = pts[(i + 1) % 10];
    verts.push(...frontApex, a[0], a[1], 0, b[0], b[1], 0);
    verts.push(...backApex, b[0], b[1], 0, a[0], a[1], 0);
  }
  const geo = new THREE.BufferGeometry();
  geo.setAttribute('position', new THREE.Float32BufferAttribute(verts, 3));
  geo.computeVertexNormals();
  return geo;
}

function buildExteriorNumberTexture(serialNo, starLit, metal) {
  const can = makeCanvas(256, 160);
  const ctx = can.getContext('2d');
  ctx.fillStyle = starLit ? metal.plaqueBg[1] : '#2c313a';
  ctx.fillRect(0, 0, 256, 160);
  ctx.strokeStyle = starLit ? metal.borderHex : '#8d96a3';
  ctx.lineWidth = 10;
  ctx.beginPath();
  ctx.ellipse(128, 80, 114, 68, 0, 0, Math.PI * 2);
  ctx.stroke();
  ctx.fillStyle = starLit ? metal.inkTop : '#d5dce6';
  ctx.font = '800 66px Georgia, serif';
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  const label = starLit && serialNo ? String(serialNo).padStart(3, '0') : '???';
  ctx.fillText(label, 128, 84, 190);
  const tex = new THREE.CanvasTexture(can);
  tex.colorSpace = THREE.SRGBColorSpace;
  return tex;
}

export function buildArchitecture(scene, config) {
  const { dna, serialNo = 42, handle = 'stargazer', daysTogether = 108, starLit = true } = config;
  const themeKey = dna.theme;
  const windowStyle = dna.windowStyle;
  const theme = THEME_PRESETS[themeKey] || THEME_PRESETS.cream_studio;
  const metal = theme.metal;

  const root = new THREE.Group();
  root.name = 'architecture';
  scene.add(root);

  const darkWoodMat = createWoodMaterial(themeKey, { dark: true, roughness: 0.36 });
  const midWoodMat = createWoodMaterial(themeKey, { dark: false, roughness: 0.42 });
  const floorMat = createHerringboneFloorMaterial(themeKey);
  const wallMat = createPlasterWallMaterial(themeKey);
  const wainscotMainMat = new THREE.MeshStandardMaterial({
    color: theme.wainscotMain,
    roughness: 0.62,
    metalness: 0.02,
  });
  const wainscotPanelMat = new THREE.MeshStandardMaterial({
    color: theme.wainscotPanel,
    roughness: 0.68,
    metalness: 0.01,
  });

  const brassMat = new THREE.MeshStandardMaterial({
    color: metal.frameColor,
    roughness: 0.26,
    metalness: 0.88,
  });
  const plaqueBezelMat = new THREE.MeshStandardMaterial({
    color: starLit ? metal.frameColor : '#7c8594',
    roughness: starLit ? 0.24 : 0.48,
    metalness: starLit ? 0.90 : 0.62,
  });
  const ironMat = new THREE.MeshStandardMaterial({
    color: '#23262e',
    roughness: 0.46,
    metalness: 0.72,
  });

  // ── 1. Dual-Tier Beveled Museum Wood Pedestal Base ─────────────────────────
  const upperTier = new THREE.Mesh(new RoundedBoxGeometry(6.36, 0.24, 6.36, 4, 0.04), midWoodMat);
  upperTier.position.set(-0.08, -0.11, -0.08);
  upperTier.receiveShadow = true;
  upperTier.castShadow = true;
  root.add(upperTier);

  const lowerTier = new THREE.Mesh(new RoundedBoxGeometry(6.66, 0.30, 6.66, 4, 0.05), darkWoodMat);
  lowerTier.position.set(-0.08, -0.37, -0.08);
  lowerTier.receiveShadow = true;
  lowerTier.castShadow = true;
  root.add(lowerTier);

  const inlayBand = new THREE.Mesh(new THREE.BoxGeometry(6.46, 0.032, 6.46), brassMat);
  inlayBand.position.set(-0.08, -0.225, -0.08);
  root.add(inlayBand);

  for (const [fx, fz] of [[-3.18, -3.18], [3.02, -3.18], [-3.18, 3.02], [3.02, 3.02]]) {
    const foot = new THREE.Mesh(new THREE.CylinderGeometry(0.16, 0.19, 0.07, 16), brassMat);
    foot.position.set(fx, -0.545, fz);
    foot.castShadow = true;
    root.add(foot);
  }

  // ── 2. Collector-Grade Precious Metal Front Plaque ─────────────────────────
  const plaqueGroup = new THREE.Group();
  plaqueGroup.name = 'collector_plaque';
  plaqueGroup.position.set(-0.04, -0.27, 3.26);
  root.add(plaqueGroup);

  const plaqueBezel = new THREE.Mesh(new RoundedBoxGeometry(3.22, 0.48, 0.09, 4, 0.024), plaqueBezelMat);
  plaqueBezel.castShadow = true;
  plaqueGroup.add(plaqueBezel);

  // Inner chamfered trim rim
  const plaqueInnerRim = new THREE.Mesh(new RoundedBoxGeometry(3.10, 0.42, 0.085, 3, 0.012), ironMat);
  plaqueInnerRim.position.z = 0.008;
  plaqueGroup.add(plaqueInnerRim);

  // 4 sculpted 3D metal corner rivets on the bezel
  for (const [rx, ry] of [[-1.53, 0.18], [1.53, 0.18], [-1.53, -0.18], [1.53, -0.18]]) {
    const rivet = new THREE.Mesh(new THREE.SphereGeometry(0.022, 10, 8), plaqueBezelMat);
    rivet.scale.set(1, 1, 0.6);
    rivet.position.set(rx, ry, 0.046);
    plaqueGroup.add(rivet);
  }

  // 3D miniature 5-point star medallion crest centered atop the bezel
  const miniStarMat = new THREE.MeshStandardMaterial({
    color: starLit ? '#ffe082' : '#8c96a6',
    emissive: new THREE.Color(starLit ? '#ffae34' : '#000000'),
    emissiveIntensity: starLit ? 0.65 : 0.0,
    roughness: starLit ? 0.18 : 0.5,
    metalness: 0.92,
  });
  const miniStarMedallion = new THREE.Mesh(new THREE.CylinderGeometry(0.11, 0.11, 0.026, 20), plaqueBezelMat);
  miniStarMedallion.rotation.x = Math.PI / 2;
  miniStarMedallion.position.set(-1.32, 0.0, 0.046);
  plaqueGroup.add(miniStarMedallion);

  const miniStarMesh = new THREE.Mesh(buildStarFacetedGeometry(0.072, 0.032, 0.024), miniStarMat);
  miniStarMesh.position.set(-1.32, 0.0, 0.056);
  plaqueGroup.add(miniStarMesh);

  const plaqueTex = createPlaqueTextures({ serialNo, handle, daysTogether, starLit, themeKey });
  const plaqueFaceMat = new THREE.MeshStandardMaterial({
    map: plaqueTex.map,
    bumpMap: plaqueTex.bumpMap,
    bumpScale: 0.014,
    roughness: starLit ? 0.28 : 0.52,
    metalness: starLit ? 0.72 : 0.45,
  });
  const plaqueFace = new THREE.Mesh(new THREE.PlaneGeometry(3.04, 0.40), plaqueFaceMat);
  plaqueFace.position.z = 0.052;
  plaqueGroup.add(plaqueFace);

  // Subtle animated metallic diagonal light sweep
  const plaqueSheenMat = createPlaqueSheenMaterial();
  plaqueSheenMat.uniforms.uColor.value.set(metal.rimHighlight);
  plaqueSheenMat.uniforms.uLit.value = starLit ? 1.0 : 0.2;
  const plaqueSheenMesh = new THREE.Mesh(new THREE.PlaneGeometry(3.04, 0.40), plaqueSheenMat);
  plaqueSheenMesh.position.z = 0.054;
  plaqueGroup.add(plaqueSheenMesh);

  // ── 3. Herringbone Floor & Edge Trim ───────────────────────────────────────
  const floor = new THREE.Mesh(new THREE.BoxGeometry(5.8, 0.04, 5.8), floorMat);
  floor.position.set(0, -0.015, 0);
  floor.receiveShadow = true;
  root.add(floor);

  const edgeFront = new THREE.Mesh(new THREE.BoxGeometry(5.86, 0.045, 0.05), darkWoodMat);
  edgeFront.position.set(0, 0, 2.91);
  root.add(edgeFront);

  const edgeRight = new THREE.Mesh(new THREE.BoxGeometry(0.05, 0.045, 5.86), darkWoodMat);
  edgeRight.position.set(2.91, 0, 0);
  root.add(edgeRight);

  // ── 4. Back Wall & Left Window Wall (Real Extruded Cutout!) ────────────────
  const wallH = 4.12;
  const wallT = 0.34;
  const backWall = new THREE.Mesh(new THREE.BoxGeometry(6.14, wallH, wallT), wallMat);
  backWall.position.set(-0.17, wallH / 2, -2.9 - wallT / 2);
  backWall.receiveShadow = true;
  backWall.castShadow = true;
  root.add(backWall);

  const backCap = new THREE.Mesh(new RoundedBoxGeometry(6.18, 0.07, wallT + 0.04, 2, 0.015), midWoodMat);
  backCap.position.set(-0.17, wallH + 0.03, -2.9 - wallT / 2);
  backCap.castShadow = true;
  root.add(backCap);

  const backEdge = new THREE.Mesh(new THREE.BoxGeometry(0.04, wallH + 0.04, wallT + 0.02), midWoodMat);
  backEdge.position.set(2.91, wallH / 2, -2.9 - wallT / 2);
  root.add(backEdge);

  const winZ = -0.25;
  const holeX = -winZ; // because left wall is rotated Y = +PI/2 so local +X maps to world -Z

  const leftShape = new THREE.Shape();
  leftShape.moveTo(-2.9, 0);
  leftShape.lineTo(3.24, 0);
  leftShape.lineTo(3.24, wallH);
  leftShape.lineTo(-2.9, wallH);
  leftShape.closePath();

  const hole = new THREE.Path();
  if (windowStyle === 'porthole_brass') {
    const portholeR = 0.94;
    const portholeY = 2.26;
    hole.absarc(holeX, portholeY, portholeR, 0, Math.PI * 2, false);
  } else if (windowStyle === 'bay_lattice') {
    const halfW = 1.22;
    const botY = 1.08;
    const topY = 3.36;
    hole.moveTo(holeX - halfW, botY);
    hole.lineTo(holeX + halfW, botY);
    hole.lineTo(holeX + halfW, topY);
    hole.lineTo(holeX - halfW, topY);
    hole.closePath();
  } else {
    // arched_french
    const halfW = 1.04;
    const botY = 1.12;
    const springY = 2.50;
    hole.moveTo(holeX - halfW, botY);
    hole.lineTo(holeX + halfW, botY);
    hole.lineTo(holeX + halfW, springY);
    hole.absarc(holeX, springY, halfW, 0, Math.PI, false);
    hole.lineTo(holeX - halfW, botY);
  }
  leftShape.holes.push(hole);

  const leftGeo = new THREE.ExtrudeGeometry(leftShape, {
    depth: wallT,
    bevelEnabled: false,
    curveSegments: 36,
  });
  const lPos = leftGeo.attributes.position;
  const lUv = leftGeo.attributes.uv;
  for (let i = 0; i < lPos.count; i++) {
    lUv.setXY(i, (lPos.getX(i) + 3) / 6.2, lPos.getY(i) / wallH);
  }
  lUv.needsUpdate = true;

  const leftWall = new THREE.Mesh(leftGeo, wallMat);
  leftWall.rotation.y = Math.PI / 2;
  leftWall.position.set(-2.9 - wallT, 0, 0);
  leftWall.receiveShadow = true;
  leftWall.castShadow = true;
  root.add(leftWall);

  const leftCap = new THREE.Mesh(new RoundedBoxGeometry(wallT + 0.04, 0.07, 6.18, 2, 0.015), midWoodMat);
  leftCap.position.set(-2.9 - wallT / 2, wallH + 0.03, -0.17);
  leftCap.castShadow = true;
  root.add(leftCap);

  const leftEdge = new THREE.Mesh(new THREE.BoxGeometry(wallT + 0.02, wallH + 0.04, 0.04), midWoodMat);
  leftEdge.position.set(-2.9 - wallT / 2, wallH / 2, 2.91);
  root.add(leftEdge);

  // ── 5. Wainscoting & Crown Molding ─────────────────────────────────────────
  function buildWainscot(width, height, isBack) {
    const g = new THREE.Group();
    const base = new THREE.Mesh(new THREE.BoxGeometry(width, 0.16, 0.05), wainscotMainMat);
    base.position.set(0, 0.08, 0.025);
    base.receiveShadow = true;
    g.add(base);

    const panelBg = new THREE.Mesh(new THREE.BoxGeometry(width, height - 0.16, 0.024), wainscotPanelMat);
    panelBg.position.set(0, 0.16 + (height - 0.16) / 2, 0.012);
    panelBg.receiveShadow = true;
    g.add(panelBg);

    const rail = new THREE.Mesh(new RoundedBoxGeometry(width, 0.065, 0.065, 2, 0.012), wainscotMainMat);
    rail.position.set(0, height, 0.03);
    rail.castShadow = true;
    rail.receiveShadow = true;
    g.add(rail);

    const crown = new THREE.Mesh(new THREE.BoxGeometry(width, 0.12, 0.08), wainscotMainMat);
    crown.position.set(0, wallH - 0.06, 0.04);
    crown.receiveShadow = true;
    g.add(crown);

    const count = 6;
    const step = width / count;
    for (let i = 0; i < count; i++) {
      const cx = -width / 2 + step * (i + 0.5);
      const pw = step - 0.18;
      const ph = 0.70;
      const cy = 0.62;
      const t = 0.032;
      const topBar = new THREE.Mesh(new THREE.BoxGeometry(pw, t, 0.025), wainscotMainMat);
      topBar.position.set(cx, cy + ph / 2, 0.026);
      const botBar = topBar.clone();
      botBar.position.y = cy - ph / 2;
      const leftBar = new THREE.Mesh(new THREE.BoxGeometry(t, ph, 0.025), wainscotMainMat);
      leftBar.position.set(cx - pw / 2, cy, 0.026);
      const rightBar = leftBar.clone();
      rightBar.position.x = cx + pw / 2;
      g.add(topBar, botBar, leftBar, rightBar);
    }

    if (isBack) {
      g.position.set(0, 0, -2.9);
    } else {
      g.rotation.y = Math.PI / 2;
      g.position.set(-2.9, 0, 0);
    }
    root.add(g);
  }
  buildWainscot(5.8, 1.04, true);
  buildWainscot(5.8, 1.04, false);

  // ── 6. Exposed Roof Beams & Warm Fairy String Lights ───────────────────────
  const backBeam = new THREE.Mesh(new RoundedBoxGeometry(5.84, 0.19, 0.2, 2, 0.02), darkWoodMat);
  backBeam.position.set(0, 3.86, -2.76);
  backBeam.castShadow = true;
  root.add(backBeam);

  const leftBeam = new THREE.Mesh(new RoundedBoxGeometry(0.2, 0.19, 5.84, 2, 0.02), darkWoodMat);
  leftBeam.position.set(-2.76, 3.86, 0);
  leftBeam.castShadow = true;
  root.add(leftBeam);

  for (const bx of [-1.75, -0.35, 1.15]) {
    const stub = new THREE.Mesh(new RoundedBoxGeometry(0.14, 0.16, 0.72, 2, 0.015), darkWoodMat);
    stub.position.set(bx, 3.92, -2.52);
    stub.castShadow = true;
    root.add(stub);
  }

  const fairyBulbMat = new THREE.MeshStandardMaterial({
    color: '#fff3d4',
    emissive: new THREE.Color('#ffb552'),
    emissiveIntensity: 2.0,
    roughness: 0.18,
    toneMapped: false,
  });
  const wireMat = new THREE.MeshStandardMaterial({ color: '#3b2b20', roughness: 0.6, metalness: 0.5 });

  function addStringLight(p0, p1, sag, bulbs) {
    const pts = [];
    for (let i = 0; i <= 24; i++) {
      const u = i / 24;
      const p = new THREE.Vector3().lerpVectors(p0, p1, u);
      p.y -= Math.sin(u * Math.PI) * sag;
      pts.push(p);
    }
    const curve = new THREE.CatmullRomCurve3(pts);
    root.add(new THREE.Mesh(new THREE.TubeGeometry(curve, 32, 0.009, 6, false), wireMat));
    for (let i = 1; i < bulbs; i++) {
      const pt = curve.getPoint(i / bulbs);
      const sock = new THREE.Mesh(new THREE.CylinderGeometry(0.016, 0.018, 0.032, 8), brassMat);
      sock.position.set(pt.x, pt.y - 0.018, pt.z);
      root.add(sock);
      const bulb = new THREE.Mesh(new THREE.SphereGeometry(0.036, 12, 10), fairyBulbMat);
      bulb.scale.set(0.88, 1.18, 0.88);
      bulb.position.set(pt.x, pt.y - 0.056, pt.z);
      root.add(bulb);
    }
  }
  addStringLight(new THREE.Vector3(-2.68, 3.76, -2.68), new THREE.Vector3(-0.35, 3.76, -2.68), 0.34, 9);
  addStringLight(new THREE.Vector3(-0.35, 3.76, -2.68), new THREE.Vector3(2.45, 3.76, -2.68), 0.36, 10);
  addStringLight(new THREE.Vector3(-2.68, 3.76, -2.68), new THREE.Vector3(-2.68, 3.76, 1.95), 0.38, 11);

  // ── 7. Window Assembly (3 Distinct Real Architectural Window Styles) ───────
  const winGroup = new THREE.Group();
  winGroup.position.set(-2.9, 0, winZ);
  root.add(winGroup);

  const rainGlassMat = createRainGlassMaterial();
  const vistaCtrl = createWindowVista(theme.vista);
  const vistaMat = new THREE.MeshBasicMaterial({ map: vistaCtrl.texture });
  const boxInnerMat = new THREE.MeshStandardMaterial({ color: '#1b202b', roughness: 0.85, side: THREE.DoubleSide });
  const curtainMat = new THREE.MeshPhysicalMaterial({
    color: theme.curtainColor,
    roughness: 0.90,
    metalness: 0,
    sheen: 0.85,
    sheenRoughness: 0.78,
    sheenColor: new THREE.Color(theme.curtainSheen),
    transparent: true,
    opacity: 0.82,
    side: THREE.DoubleSide,
  });

  const curtains = [];
  let sillY = 1.12;
  let sillZSpan = 0.85;

  function buildCurtain(sideSign, zOffset, width = 0.56, height = 2.62, yCenter = 2.36) {
    const geo = new THREE.PlaneGeometry(width, height, 18, 28);
    const pos = geo.attributes.position;
    const basePos = new Float32Array(pos.array);
    for (let i = 0; i < pos.count; i++) {
      const gx = pos.getX(i);
      const gy = pos.getY(i);
      const t = (height / 2 - gy) / height;
      const pinch = Math.exp(-Math.pow((t - 0.62) / 0.22, 2));
      const nx = gx * (1 - 0.44 * pinch) + sideSign * pinch * 0.14;
      const nz = Math.sin(gx * 26) * (0.048 - 0.015 * pinch);
      pos.setXYZ(i, nx, gy, nz);
      basePos[i * 3] = nx;
      basePos[i * 3 + 1] = gy;
      basePos[i * 3 + 2] = nz;
    }
    geo.computeVertexNormals();
    geo.userData.basePos = basePos;
    geo.userData.curtainH = height;

    const mesh = new THREE.Mesh(geo, curtainMat);
    mesh.rotation.y = Math.PI / 2;
    mesh.position.set(0.11, yCenter, sideSign * zOffset);
    mesh.castShadow = true;
    winGroup.add(mesh);

    const clasp = new THREE.Mesh(new THREE.CylinderGeometry(0.088, 0.092, 0.036, 16), brassMat);
    clasp.scale.set(0.62, 1, 1.35);
    clasp.position.set(0.10, yCenter - 0.34, sideSign * (zOffset + 0.12));
    winGroup.add(clasp);

    curtains.push(mesh);
  }

  if (windowStyle === 'porthole_brass') {
    const R = 0.94;
    const cy = 2.26;
    sillY = 1.15;
    sillZSpan = 0.62;

    // Deep brass cylindrical sleeve through the wall thickness
    const sleeve = new THREE.Mesh(
      new THREE.CylinderGeometry(R + 0.03, R + 0.03, wallT + 0.06, 40, 1, true),
      brassMat,
    );
    sleeve.rotation.z = Math.PI / 2;
    sleeve.position.set(-wallT / 2, cy, 0);
    winGroup.add(sleeve);

    // Heavy stepped brass inner & outer flange rings
    const outerRing = new THREE.Mesh(new THREE.TorusGeometry(R + 0.055, 0.085, 16, 48), brassMat);
    outerRing.rotation.y = Math.PI / 2;
    outerRing.position.set(0.02, cy, 0);
    outerRing.castShadow = true;
    winGroup.add(outerRing);

    const innerRim = new THREE.Mesh(new THREE.TorusGeometry(R - 0.015, 0.032, 12, 48), darkWoodMat);
    innerRim.rotation.y = Math.PI / 2;
    innerRim.position.set(-0.04, cy, 0);
    winGroup.add(innerRim);

    // 12 nautical brass hex rivets + 2 locking dogs
    for (let i = 0; i < 12; i++) {
      const ang = (i / 12) * Math.PI * 2;
      const bolt = new THREE.Mesh(new THREE.CylinderGeometry(0.028, 0.032, 0.055, 6), brassMat);
      bolt.rotation.z = Math.PI / 2;
      bolt.position.set(0.085, cy + Math.sin(ang) * (R + 0.06), Math.cos(ang) * (R + 0.06));
      winGroup.add(bolt);
    }
    for (const s of [-1, 1]) {
      const dog = new THREE.Mesh(new RoundedBoxGeometry(0.08, 0.05, 0.16, 2, 0.01), brassMat);
      dog.position.set(0.09, cy, s * (R + 0.12));
      winGroup.add(dog);
    }

    // Fine brass nautical cross-mullions
    const hBar = new THREE.Mesh(new THREE.BoxGeometry(0.04, 0.036, R * 1.96), brassMat);
    hBar.position.set(-0.14, cy, 0);
    const vBar = new THREE.Mesh(new THREE.BoxGeometry(0.04, R * 1.96, 0.036), brassMat);
    vBar.position.set(-0.14, cy, 0);
    winGroup.add(hBar, vBar);

    // Compact brass-bracket wooden sill ledge below the porthole for sill props
    const ledge = new THREE.Mesh(new RoundedBoxGeometry(0.32, 0.075, 1.56, 3, 0.018), midWoodMat);
    ledge.position.set(0.10, sillY - 0.035, 0);
    ledge.castShadow = true;
    ledge.receiveShadow = true;
    winGroup.add(ledge);
    for (const sz of [-0.52, 0.52]) {
      const br = new THREE.Mesh(new THREE.BoxGeometry(0.22, 0.12, 0.04), brassMat);
      br.position.set(0.08, sillY - 0.11, sz);
      winGroup.add(br);
    }

    // Circular rain glass disc
    const glassMesh = new THREE.Mesh(new THREE.CircleGeometry(R, 40), rainGlassMat);
    glassMesh.rotation.y = Math.PI / 2;
    glassMesh.position.set(-0.18, cy, 0);
    winGroup.add(glassMesh);

    // Recessed vista box behind porthole
    const vistaPlane = new THREE.Mesh(new THREE.PlaneGeometry(2.4, 2.5), vistaMat);
    vistaPlane.rotation.y = Math.PI / 2;
    vistaPlane.position.set(-0.62, cy, 0);
    winGroup.add(vistaPlane);

    const backPlate = new THREE.Mesh(new THREE.BoxGeometry(0.06, 2.56, 2.46), darkWoodMat);
    backPlate.position.set(-0.66, cy, 0);
    const topB = new THREE.Mesh(new THREE.BoxGeometry(0.36, 0.06, 2.46), boxInnerMat);
    topB.position.set(-0.5, cy + 1.25, 0);
    const botB = topB.clone(); botB.position.y = cy - 1.25;
    const sB1 = new THREE.Mesh(new THREE.BoxGeometry(0.36, 2.56, 0.06), boxInnerMat);
    sB1.position.set(-0.5, cy, -1.20);
    const sB2 = sB1.clone(); sB2.position.z = 1.20;
    winGroup.add(backPlate, topB, botB, sB1, sB2);
  } else if (windowStyle === 'bay_lattice') {
    const halfW = 1.22;
    const botY = 1.08;
    const topY = 3.36;
    const h = topY - botY;
    const cy = (botY + topY) / 2;
    sillY = botY;
    sillZSpan = 1.02;

    // Deep projecting bay sill (clearance tested against window_desk!)
    const sill = new THREE.Mesh(new RoundedBoxGeometry(0.46, 0.09, halfW * 2 + 0.32, 3, 0.022), midWoodMat);
    sill.position.set(0.06, botY - 0.035, 0);
    sill.castShadow = true;
    sill.receiveShadow = true;
    winGroup.add(sill);

    // Crisp outer wooden box casing & pediment cornice
    const leftJam = new THREE.Mesh(new RoundedBoxGeometry(0.11, h + 0.06, 0.095, 2, 0.015), wainscotMainMat);
    leftJam.position.set(0.015, cy, -halfW - 0.025);
    const rightJam = leftJam.clone();
    rightJam.position.z = halfW + 0.025;
    const header = new THREE.Mesh(new RoundedBoxGeometry(0.14, 0.12, halfW * 2 + 0.28, 2, 0.018), wainscotMainMat);
    header.position.set(0.025, topY + 0.04, 0);
    header.castShadow = true;
    winGroup.add(leftJam, rightJam, header);

    // 3x3 fine timber lattice grid mullions
    for (const mz of [-halfW / 3, halfW / 3]) {
      const m = new THREE.Mesh(new THREE.BoxGeometry(0.055, h, 0.04), midWoodMat);
      m.position.set(-0.14, cy, mz);
      winGroup.add(m);
    }
    for (const frac of [0.33, 0.67]) {
      const m = new THREE.Mesh(new THREE.BoxGeometry(0.055, 0.04, halfW * 2), midWoodMat);
      m.position.set(-0.14, botY + h * frac, 0);
      winGroup.add(m);
    }
    const latch = new THREE.Mesh(new THREE.BoxGeometry(0.032, 0.09, 0.032), brassMat);
    latch.position.set(-0.10, botY + h * 0.33, halfW / 3 + 0.04);
    winGroup.add(latch);

    // Rectangular rain glass
    const glassMesh = new THREE.Mesh(new THREE.PlaneGeometry(halfW * 2, h), rainGlassMat);
    glassMesh.rotation.y = Math.PI / 2;
    glassMesh.position.set(-0.18, cy, 0);
    winGroup.add(glassMesh);

    // Recessed wide vista box
    const vistaPlane = new THREE.Mesh(new THREE.PlaneGeometry(2.86, 2.66), vistaMat);
    vistaPlane.rotation.y = Math.PI / 2;
    vistaPlane.position.set(-0.62, cy, 0);
    winGroup.add(vistaPlane);

    const backPlate = new THREE.Mesh(new THREE.BoxGeometry(0.06, 2.72, 2.92), darkWoodMat);
    backPlate.position.set(-0.66, cy, 0);
    const topB = new THREE.Mesh(new THREE.BoxGeometry(0.36, 0.06, 2.92), boxInnerMat);
    topB.position.set(-0.5, cy + 1.33, 0);
    const botB = topB.clone(); botB.position.y = cy - 1.33;
    const sB1 = new THREE.Mesh(new THREE.BoxGeometry(0.36, 2.72, 0.06), boxInnerMat);
    sB1.position.set(-0.5, cy, -1.43);
    const sB2 = sB1.clone(); sB2.position.z = 1.43;
    winGroup.add(backPlate, topB, botB, sB1, sB2);

    // Brass rod + wide-framed sheer curtains
    const rod = new THREE.Mesh(new THREE.CylinderGeometry(0.022, 0.022, 3.06, 12), brassMat);
    rod.rotation.x = Math.PI / 2;
    rod.position.set(0.11, 3.58, 0);
    winGroup.add(rod);
    for (const rz of [-1.56, 1.56]) {
      const finial = new THREE.Mesh(new THREE.SphereGeometry(0.048, 12, 10), brassMat);
      finial.position.set(0.11, 3.58, rz);
      winGroup.add(finial);
    }
    buildCurtain(-1, 1.30, 0.50, 2.52, 2.31);
    buildCurtain(1, 1.30, 0.50, 2.52, 2.31);
  } else {
    // arched_french (signature masterpiece arch!)
    const halfW = 1.04;
    const botY = 1.12;
    const springY = 2.50;
    sillY = botY;
    sillZSpan = 0.85;

    const sill = new THREE.Mesh(new RoundedBoxGeometry(0.46, 0.09, halfW * 2 + 0.3, 3, 0.022), midWoodMat);
    sill.position.set(0.06, botY - 0.035, 0);
    sill.castShadow = true;
    sill.receiveShadow = true;
    winGroup.add(sill);

    const jamL = new THREE.Mesh(new RoundedBoxGeometry(0.1, springY - botY, 0.09, 2, 0.015), wainscotMainMat);
    jamL.position.set(0.01, (botY + springY) / 2, -halfW - 0.02);
    const jamR = jamL.clone();
    jamR.position.z = halfW + 0.02;
    winGroup.add(jamL, jamR);

    const archPts = [];
    for (let i = 0; i <= 28; i++) {
      const ang = (i / 28) * Math.PI;
      archPts.push(new THREE.Vector3(0.01, springY + Math.sin(ang) * (halfW + 0.02), -Math.cos(ang) * (halfW + 0.02)));
    }
    const archTrim = new THREE.Mesh(
      new THREE.TubeGeometry(new THREE.CatmullRomCurve3(archPts), 32, 0.052, 10, false),
      wainscotMainMat,
    );
    archTrim.castShadow = true;
    winGroup.add(archTrim);

    // Mullions & arched sunburst bars
    const vCenter = new THREE.Mesh(new THREE.BoxGeometry(0.055, springY - botY + halfW, 0.042), midWoodMat);
    vCenter.position.set(-0.15, botY + (springY - botY + halfW) / 2, 0);
    const hSpring = new THREE.Mesh(new THREE.BoxGeometry(0.055, 0.048, halfW * 2), midWoodMat);
    hSpring.position.set(-0.15, springY, 0);
    const hMid = new THREE.Mesh(new THREE.BoxGeometry(0.055, 0.038, halfW * 2), midWoodMat);
    hMid.position.set(-0.15, botY + (springY - botY) * 0.48, 0);
    winGroup.add(vCenter, hSpring, hMid);

    for (const ang of [Math.PI * 0.25, Math.PI * 0.75]) {
      const ray = new THREE.Mesh(new THREE.BoxGeometry(0.04, halfW, 0.03), midWoodMat);
      ray.position.set(-0.15, springY + Math.sin(ang) * halfW * 0.5, -Math.cos(ang) * halfW * 0.5);
      ray.rotation.x = Math.PI / 2 - ang;
      winGroup.add(ray);
    }
    const latch = new THREE.Mesh(new THREE.BoxGeometry(0.03, 0.07, 0.03), brassMat);
    latch.position.set(-0.11, botY + (springY - botY) * 0.48, 0.04);
    winGroup.add(latch);

    // Arched rain glass
    const gShape = new THREE.Shape();
    gShape.moveTo(-halfW, botY);
    gShape.lineTo(halfW, botY);
    gShape.lineTo(halfW, springY);
    gShape.absarc(0, springY, halfW, 0, Math.PI, false);
    gShape.closePath();
    const gGeo = new THREE.ShapeGeometry(gShape, 32);
    const gp = gGeo.attributes.position;
    const gu = gGeo.attributes.uv;
    for (let i = 0; i < gp.count; i++) {
      gu.setXY(i, (gp.getX(i) + halfW) / (halfW * 2), (gp.getY(i) - botY) / (springY + halfW - botY));
    }
    gu.needsUpdate = true;
    const glassMesh = new THREE.Mesh(gGeo, rainGlassMat);
    glassMesh.rotation.y = Math.PI / 2;
    glassMesh.position.set(-0.18, 0, 0);
    winGroup.add(glassMesh);

    const vistaPlane = new THREE.Mesh(new THREE.PlaneGeometry(2.5, 2.86), vistaMat);
    vistaPlane.rotation.y = Math.PI / 2;
    vistaPlane.position.set(-0.62, botY + 1.28, 0);
    winGroup.add(vistaPlane);

    const backPlate = new THREE.Mesh(new THREE.BoxGeometry(0.06, 2.9, 2.54), darkWoodMat);
    backPlate.position.set(-0.66, botY + 1.28, 0);
    const topB = new THREE.Mesh(new THREE.BoxGeometry(0.36, 0.06, 2.54), boxInnerMat);
    topB.position.set(-0.5, botY + 2.71, 0);
    const botB = topB.clone(); botB.position.y = botY - 0.14;
    const sB1 = new THREE.Mesh(new THREE.BoxGeometry(0.36, 2.9, 0.06), boxInnerMat);
    sB1.position.set(-0.5, botY + 1.28, -1.25);
    const sB2 = sB1.clone(); sB2.position.z = 1.25;
    winGroup.add(backPlate, topB, botB, sB1, sB2);

    const rod = new THREE.Mesh(new THREE.CylinderGeometry(0.022, 0.022, 2.78, 12), brassMat);
    rod.rotation.x = Math.PI / 2;
    rod.position.set(0.11, 3.68, 0);
    winGroup.add(rod);
    for (const rz of [-1.42, 1.42]) {
      const finial = new THREE.Mesh(new THREE.SphereGeometry(0.048, 12, 10), brassMat);
      finial.position.set(0.11, 3.68, rz);
      winGroup.add(finial);
    }
    buildCurtain(-1, 1.12);
    buildCurtain(1, 1.12);
  }

  // ── 8. Volumetric Window Light Shaft ───────────────────────────────────────
  const shaftMat = createLightShaftMaterial();
  const shaftGroup = new THREE.Group();
  shaftGroup.position.set(-2.78, 2.48, winZ);
  shaftGroup.rotation.z = -0.62;
  root.add(shaftGroup);
  const sh1 = new THREE.Mesh(new THREE.PlaneGeometry(1.75, 4.1), shaftMat);
  sh1.position.set(0, -1.95, 0);
  sh1.rotation.y = Math.PI / 2;
  const sh2 = new THREE.Mesh(new THREE.PlaneGeometry(1.55, 4.1), shaftMat);
  sh2.position.set(0, -1.95, 0);
  sh2.rotation.y = Math.PI / 2 + 0.55;
  shaftGroup.add(sh1, sh2);

  // ── 9. Exterior 360° Section Craft (Warm Sconce, Dynamic Number Plate & Flower Box) ──
  const lanternGroup = new THREE.Group();
  lanternGroup.position.set(-3.26, 2.82, 1.55);
  root.add(lanternGroup);
  const arm = new THREE.Mesh(new THREE.BoxGeometry(0.32, 0.035, 0.035), ironMat);
  arm.position.set(-0.16, 0.14, 0);
  const hood = new THREE.Mesh(new THREE.ConeGeometry(0.13, 0.10, 6), ironMat);
  hood.position.set(-0.28, 0.05, 0);
  const lanternGlassMat = new THREE.MeshStandardMaterial({
    color: '#ffe5b0',
    emissive: new THREE.Color('#ffad42'),
    emissiveIntensity: 2.6,
    roughness: 0.2,
    toneMapped: false,
  });
  const lanternBody = new THREE.Mesh(new THREE.CylinderGeometry(0.085, 0.07, 0.18, 6), lanternGlassMat);
  lanternBody.position.set(-0.28, -0.08, 0);
  const lanternBase = new THREE.Mesh(new THREE.CylinderGeometry(0.08, 0.04, 0.05, 6), ironMat);
  lanternBase.position.set(-0.28, -0.19, 0);
  lanternGroup.add(arm, hood, lanternBody, lanternBase);

  const extNumTex = buildExteriorNumberTexture(serialNo, starLit, metal);
  const extPlateRim = new THREE.Mesh(new THREE.CylinderGeometry(0.19, 0.19, 0.035, 24), plaqueBezelMat);
  extPlateRim.rotation.z = Math.PI / 2;
  extPlateRim.scale.set(0.7, 1, 1.15);
  extPlateRim.position.set(-3.255, 2.22, 1.55);
  root.add(extPlateRim);

  const extPlateFaceMat = new THREE.MeshStandardMaterial({
    map: extNumTex,
    roughness: 0.35,
    metalness: 0.55,
  });
  const extPlateFace = new THREE.Mesh(new THREE.CircleGeometry(0.17, 24), extPlateFaceMat);
  extPlateFace.rotation.y = -Math.PI / 2;
  extPlateFace.scale.set(1.15, 0.7, 1);
  extPlateFace.position.set(-3.276, 2.22, 1.55);
  root.add(extPlateFace);

  const flowerBox = new THREE.Mesh(new RoundedBoxGeometry(0.36, 0.24, 1.85, 2, 0.02), midWoodMat);
  flowerBox.position.set(-3.46, 0.76, winZ);
  flowerBox.castShadow = true;
  root.add(flowerBox);

  const leafMat = new THREE.MeshStandardMaterial({ color: '#3b6b45', roughness: 0.65 });
  const bloomMat = new THREE.MeshStandardMaterial({ color: theme.exteriorFlower, roughness: 0.55 });
  for (let i = 0; i < 18; i++) {
    const fz = winZ - 0.78 + (i / 17) * 1.56;
    const bush = new THREE.Mesh(new THREE.DodecahedronGeometry(0.085 + (i % 3) * 0.022, 1), leafMat);
    bush.position.set(-3.52 - (i % 2) * 0.05, 0.90 + (i % 3) * 0.028, fz);
    root.add(bush);
    if (i % 2 === 0) {
      const fl = new THREE.Mesh(new THREE.SphereGeometry(0.036, 8, 8), bloomMat);
      fl.position.set(-3.60, 0.97 + (i % 2) * 0.02, fz + 0.03);
      root.add(fl);
    }
  }

  let plaqueSweepBoost = 0;

  return {
    root,
    sillInfo: { y: sillY, zCenter: winZ, halfSpan: sillZSpan },
    rainGlassMat,
    shaftMat,
    vistaCtrl,
    fairyBulbMat,
    lanternGlassMat,
    triggerPlaqueSweep() {
      plaqueSweepBoost = 1.0;
    },
    updatePlaque(nextCfg) {
      const lit = !!nextCfg.starLit;
      const oldMap = plaqueFaceMat.map;
      const oldBump = plaqueFaceMat.bumpMap;
      const nextTex = createPlaqueTextures({ ...nextCfg, themeKey });
      plaqueFaceMat.map = nextTex.map;
      plaqueFaceMat.bumpMap = nextTex.bumpMap;
      plaqueFaceMat.roughness = lit ? 0.28 : 0.52;
      plaqueFaceMat.metalness = lit ? 0.72 : 0.45;
      plaqueFaceMat.needsUpdate = true;
      oldMap?.dispose();
      oldBump?.dispose();

      plaqueBezelMat.color.set(lit ? metal.frameColor : '#7c8594');
      plaqueBezelMat.roughness = lit ? 0.24 : 0.48;
      plaqueBezelMat.metalness = lit ? 0.90 : 0.62;

      miniStarMat.color.set(lit ? '#ffe082' : '#8c96a6');
      miniStarMat.emissive.set(lit ? '#ffae34' : '#000000');
      miniStarMat.emissiveIntensity = lit ? 0.65 : 0.0;
      plaqueSheenMat.uniforms.uLit.value = lit ? 1.0 : 0.2;

      const oldExt = extPlateFaceMat.map;
      extPlateFaceMat.map = buildExteriorNumberTexture(nextCfg.serialNo, lit, metal);
      extPlateFaceMat.needsUpdate = true;
      oldExt?.dispose();
    },
    animate(t, dt, mood) {
      rainGlassMat.uniforms.uTime.value = t;
      shaftMat.uniforms.uTime.value = t;
      plaqueSheenMat.uniforms.uTime.value = t;
      if (plaqueSweepBoost > 0) {
        plaqueSweepBoost = Math.max(0, plaqueSweepBoost - dt * 0.9);
      }
      plaqueSheenMat.uniforms.uBoost.value = plaqueSweepBoost;

      for (let i = 0; i < curtains.length; i++) {
        const c = curtains[i];
        const pos = c.geometry.attributes.position;
        const base = c.geometry.userData.basePos;
        const h = c.geometry.userData.curtainH || 2.62;
        for (let k = 0; k < pos.count; k++) {
          const frac = (h / 2 - base[k * 3 + 1]) / h;
          const sway = Math.sin(t * 1.45 + frac * 2.8 + i * 1.3) * 0.045 * frac * frac;
          pos.setZ(k, base[k * 3 + 2] + sway);
        }
        pos.needsUpdate = true;
      }
      vistaCtrl.redraw(mood, t);
    },
  };
}
