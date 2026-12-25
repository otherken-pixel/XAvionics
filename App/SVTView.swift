import SwiftUI
import MetalKit
import simd

/// Shared 3D conformal camera math used by BOTH the Metal SVT terrain shader AND
/// the SwiftUI Canvas conformal overlays (3D runways, airport signposts, Pathways, FPM).
/// Guarantees pixel-locked alignment with PFDView's (600, 204) center and 10 px/deg pitch scale.
struct SVTCamera {
    static let canvasWidth: Double = 1180
    static let canvasHeight: Double = 708
    static let center = CGPoint(x: 600, y: 204)
    static let pixelsPerDegree: Double = 10.0
    static let focalLength: Double = pixelsPerDegree / tan(1.0.radians) // ~572.958 canvas px

    let position: GeoPoint
    let altitudeMeters: Double
    let trueHeading: Double // degrees true
    let pitch: Double       // degrees, + nose up
    let roll: Double        // degrees, + right wing down
    let viewportWidth: Double
    let viewportHeight: Double
    let viewportCenter: CGPoint
    let focalLen: Double

    private let cosLat: Double
    private let sinH: Double, cosH: Double
    private let sinP: Double, cosP: Double
    private let sinR: Double, cosR: Double

    init(position: GeoPoint, altitudeMeters: Double, trueHeading: Double, pitch: Double, roll: Double,
         viewportWidth: Double = SVTCamera.canvasWidth,
         viewportHeight: Double = SVTCamera.canvasHeight,
         viewportCenter: CGPoint = SVTCamera.center,
         pixelsPerDegree: Double = SVTCamera.pixelsPerDegree) {
        self.position = position
        self.altitudeMeters = altitudeMeters
        self.trueHeading = trueHeading
        self.pitch = pitch
        self.roll = roll
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        self.viewportCenter = viewportCenter
        self.focalLen = pixelsPerDegree / tan(1.0.radians)
        self.cosLat = max(0.2, cos(position.lat.radians))
        self.sinH = sin(trueHeading.radians); self.cosH = cos(trueHeading.radians)
        self.sinP = sin(pitch.radians);       self.cosP = cos(pitch.radians)
        self.sinR = sin(roll.radians);        self.cosR = cos(roll.radians)
    }

    /// Converts a geographic point (with MSL altitude in feet) to local ENU meters relative to aircraft.
    func enu(of point: GeoPoint, altitudeFt: Double) -> SIMD3<Double> {
        var dLon = point.lon - position.lon
        if dLon > 180 { dLon -= 360 } else if dLon < -180 { dLon += 360 }
        let east = dLon * 111_320.0 * cosLat
        let north = (point.lat - position.lat) * 111_320.0
        let up = altitudeFt * 0.3048 - altitudeMeters
        return SIMD3<Double>(east, up, north)
    }

    /// Projects a world point onto the 1180 x 708 PFD canvas, returning nil if behind the camera.
    func project(_ point: GeoPoint, altitudeFt: Double) -> (screen: CGPoint, depthMeters: Double)? {
        projectENU(enu(of: point, altitudeFt: altitudeFt))
    }

    /// Transforms a local ENU meter offset into rotated camera space: (right, up, forward).
    func cameraSpace(_ enu: SIMD3<Double>) -> SIMD3<Double> {
        let forward = enu.x * sinH + enu.z * cosH
        let right   = enu.x * cosH - enu.z * sinH
        let up      = enu.y

        let forward1 = forward * cosP + up * sinP
        let up1      = -forward * sinP + up * cosP
        let right2   = right * cosR - up1 * sinR
        let up2      = right * sinR + up1 * cosR
        return SIMD3<Double>(right2, up2, forward1)
    }

    /// Projects a camera-space point (with `z > 0`) onto the PFD canvas.
    func projectCameraSpace(_ camPt: SIMD3<Double>) -> CGPoint? {
        guard camPt.z > 0.5 else { return nil }
        let sx = viewportCenter.x + focalLen * (camPt.x / camPt.z)
        let sy = viewportCenter.y - focalLen * (camPt.y / camPt.z)
        guard sx.isFinite, sy.isFinite else { return nil }
        return CGPoint(x: sx, y: sy)
    }

    /// Projects a local ENU meter offset relative to the aircraft onto the 1180 x 708 PFD canvas.
    func projectENU(_ enu: SIMD3<Double>, nearZ: Double = 20.0) -> (screen: CGPoint, depthMeters: Double)? {
        let c = cameraSpace(enu)
        guard c.z > nearZ, let pt = projectCameraSpace(c) else { return nil }
        return (pt, c.z)
    }

    /// Clips a 3D ENU polygon against the camera near plane (`forward >= nearZ`) using
    /// Sutherland-Hodgman clipping, returning screen-space vertices (or empty if fully behind camera).
    func clipPolygonENU(_ points: [SIMD3<Double>], nearZ: Double = 2.0) -> [CGPoint] {
        guard points.count >= 3 else { return [] }
        let camPts = points.map(cameraSpace)
        var clipped: [SIMD3<Double>] = []
        clipped.reserveCapacity(camPts.count + 2)

        for i in camPts.indices {
            let prev = camPts[i == 0 ? camPts.count - 1 : i - 1]
            let curr = camPts[i]
            let prevIn = prev.z >= nearZ
            let currIn = curr.z >= nearZ
            if prevIn && currIn {
                clipped.append(curr)
            } else if prevIn && !currIn {
                let denom = curr.z - prev.z
                if abs(denom) > 1e-6 {
                    let t = (nearZ - prev.z) / denom
                    clipped.append(prev + (curr - prev) * t)
                }
            } else if !prevIn && currIn {
                let denom = curr.z - prev.z
                if abs(denom) > 1e-6 {
                    let t = (nearZ - prev.z) / denom
                    clipped.append(prev + (curr - prev) * t)
                }
                clipped.append(curr)
            }
        }
        guard clipped.count >= 3 else { return [] }
        let projected = clipped.compactMap(projectCameraSpace)
        return projected.count >= 3 ? projected : []
    }

    /// Clips a 3D ENU line segment against the camera near plane (`forward >= nearZ`).
    func clipSegmentENU(_ a: SIMD3<Double>, _ b: SIMD3<Double>, nearZ: Double = 2.0) -> (CGPoint, CGPoint)? {
        var ca = cameraSpace(a)
        var cb = cameraSpace(b)
        if ca.z < nearZ && cb.z < nearZ { return nil }
        if ca.z < nearZ {
            let denom = cb.z - ca.z
            guard abs(denom) > 1e-6 else { return nil }
            let t = (nearZ - ca.z) / denom
            ca = ca + (cb - ca) * t
        } else if cb.z < nearZ {
            let denom = cb.z - ca.z
            guard abs(denom) > 1e-6 else { return nil }
            let t = (nearZ - ca.z) / denom
            cb = ca + (cb - ca) * t
        }
        guard let pa = projectCameraSpace(ca), let pb = projectCameraSpace(cb) else { return nil }
        return (pa, pb)
    }

    /// Projects a direction given by (trueBearingDeg, elevationAngleDeg) onto the PFD canvas
    /// (used for horizon heading ticks and Flight Path Marker).
    func projectDirection(trueBearing: Double, elevationDeg: Double) -> CGPoint? {
        let el = elevationDeg.radians
        let brg = trueBearing.radians
        let horiz = cos(el)
        let enu = SIMD3<Double>(sin(brg) * horiz, sin(el), cos(brg) * horiz) * 10_000.0
        return projectENU(enu)?.screen
    }

    /// Builds the exact Metal 4x4 view-projection matrix mapping mesh-anchor-local ENU (m)
    /// into Metal clip space locked pixel-for-pixel to the 1180 x 708 PFD viewport.
    func metalViewProjection(meshAnchor: GeoPoint) -> (viewProj: simd_float4x4, cameraLocalPos: SIMD3<Float>) {
        let anchorCosLat = max(0.2, cos(meshAnchor.lat.radians))
        var dLon = position.lon - meshAnchor.lon
        if dLon > 180 { dLon -= 360 } else if dLon < -180 { dLon += 360 }
        let camE = Float(dLon * 111_320.0 * anchorCosLat)
        let camN = Float((position.lat - meshAnchor.lat) * 111_320.0)
        let camU = Float(altitudeMeters)
        let camLocal = SIMD3<Float>(camE, camU, camN)

        // Translation: p_rel = p_mesh - camLocal
        let tMat = simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(-camE, -camU, -camN, 1)
        ))

        // Heading rotation: maps (E, U, N) -> (right, up, forward)
        let sH = Float(sinH), cH = Float(cosH)
        let rHeading = simd_float4x4(columns: (
            SIMD4<Float>( cH, 0,  sH, 0),
            SIMD4<Float>(  0, 1,   0, 0),
            SIMD4<Float>(-sH, 0,  cH, 0),
            SIMD4<Float>(  0, 0,   0, 1)
        ))

        // Pitch rotation: (right, up1, forward1)
        let sP = Float(sinP), cP = Float(cosP)
        let rPitch = simd_float4x4(columns: (
            SIMD4<Float>(1,   0,  0, 0),
            SIMD4<Float>(0,  cP, sP, 0),
            SIMD4<Float>(0, -sP, cP, 0),
            SIMD4<Float>(0,   0,  0, 1)
        ))

        // Roll rotation: (right2, up2, forward1)
        let sR = Float(sinR), cR = Float(cosR)
        let rRoll = simd_float4x4(columns: (
            SIMD4<Float>( cR, sR, 0, 0),
            SIMD4<Float>(-sR, cR, 0, 0),
            SIMD4<Float>(  0,  0, 1, 0),
            SIMD4<Float>(  0,  0, 0, 1)
        ))

        // Reversed-Z off-center perspective projection into Metal NDC [-1,1] x [-1,1] x [0,1]
        // Maps nearZ -> 1.0 and farZ -> 0.0 for maximum float32 depth precision out to 35 NM.
        let halfW = Float(viewportWidth * 0.5)
        let halfH = Float(viewportHeight * 0.5)
        let fx = Float(focalLen) / halfW
        let fy = Float(focalLen) / halfH
        let cx = (Float(viewportCenter.x) - halfW) / halfW
        let cy = (halfH - Float(viewportCenter.y)) / halfH
        let nearZ: Float = 15.0
        let farZ: Float = 65_000.0
        let zA = -nearZ / (farZ - nearZ)
        let zB = (farZ * nearZ) / (farZ - nearZ)

        // clipX = fx*right2 + cx*fwd1
        // clipY = fy*up2    + cy*fwd1
        // clipZ = zA*fwd1   + zB
        // clipW = fwd1
        let proj = simd_float4x4(columns: (
            SIMD4<Float>(fx,  0,  0, 0),
            SIMD4<Float>( 0, fy,  0, 0),
            SIMD4<Float>(cx, cy, zA, 1),
            SIMD4<Float>( 0,  0, zB, 0)
        ))

        return (proj * rRoll * rPitch * rHeading * tMat, camLocal)
    }
}

// MARK: - Metal SVT Background View (60 FPS GPU Terrain Under-Layer)

struct SVTMetalView: UIViewRepresentable {
    let camera: SVTCamera
    let tawsEnabled: Bool
    var aglFeet: Double = 500
    let terrainRevision: Int
    var preferredFPS: Int = 30

    func makeCoordinator() -> SVTRenderer {
        SVTRenderer()
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = context.coordinator.device
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.clearColor = MTLClearColor(red: 0.11, green: 0.27, blue: 0.72, alpha: 1.0)
        view.clearDepth = 0.0 // Reversed-Z far plane
        view.preferredFramesPerSecond = preferredFPS
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.isOpaque = true
        view.isUserInteractionEnabled = false
        view.delegate = context.coordinator
        context.coordinator.configurePipelines(for: view)
        context.coordinator.updateState(camera: camera, tawsEnabled: tawsEnabled,
                                        aglFeet: aglFeet, revision: terrainRevision)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        if uiView.preferredFramesPerSecond != preferredFPS {
            uiView.preferredFramesPerSecond = preferredFPS
        }
        context.coordinator.updateState(camera: camera, tawsEnabled: tawsEnabled,
                                        aglFeet: aglFeet, revision: terrainRevision)
    }
}

final class SVTRenderer: NSObject, MTKViewDelegate {
    private struct Uniforms {
        var viewProj: simd_float4x4
        var cameraAndAlt: SIMD4<Float>
        var attitudeAndFlags: SIMD4<Float>
        var optics: SIMD4<Float>
    }

    let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private var skyPipeline: MTLRenderPipelineState?
    private var terrainPipeline: MTLRenderPipelineState?
    private var depthState: MTLDepthStencilState?
    private var skyDepthState: MTLDepthStencilState?

    private var vertexBuffer: MTLBuffer?
    private var indexBuffer: MTLBuffer?
    private var indexCount = 0
    private var meshAnchor: GeoPoint?
    private var meshHasRealTerrain = false
    private var meshRevision = -1
    private var isBuildingMesh = false

    private var camera: SVTCamera?
    private var tawsEnabled = true
    private var aglFeet: Double = 500
    private var latestRevision = 0

    override init() {
        let dev = MTLCreateSystemDefaultDevice()
        self.device = dev
        self.commandQueue = dev?.makeCommandQueue()
        super.init()
    }

    func configurePipelines(for view: MTKView) {
        guard let device,
              let library = try? device.makeLibrary(source: Self.shaderSource, options: nil) else { return }

        // Sky pass pipeline
        let skyDesc = MTLRenderPipelineDescriptor()
        skyDesc.vertexFunction = library.makeFunction(name: "svtSkyVertex")
        skyDesc.fragmentFunction = library.makeFunction(name: "svtSkyFragment")
        skyDesc.colorAttachments[0].pixelFormat = view.colorPixelFormat
        skyDesc.depthAttachmentPixelFormat = view.depthStencilPixelFormat
        skyPipeline = try? device.makeRenderPipelineState(descriptor: skyDesc)

        // Terrain pass pipeline
        let vDesc = MTLVertexDescriptor()
        vDesc.attributes[0].format = .float3
        vDesc.attributes[0].offset = 0
        vDesc.attributes[0].bufferIndex = 0
        vDesc.attributes[1].format = .float3
        vDesc.attributes[1].offset = MemoryLayout<SIMD3<Float>>.stride
        vDesc.attributes[1].bufferIndex = 0
        vDesc.layouts[0].stride = MemoryLayout<TerrainStore.SVTVertex>.stride

        let terDesc = MTLRenderPipelineDescriptor()
        terDesc.vertexFunction = library.makeFunction(name: "svtTerrainVertex")
        terDesc.fragmentFunction = library.makeFunction(name: "svtTerrainFragment")
        terDesc.vertexDescriptor = vDesc
        terDesc.colorAttachments[0].pixelFormat = view.colorPixelFormat
        terDesc.depthAttachmentPixelFormat = view.depthStencilPixelFormat
        terrainPipeline = try? device.makeRenderPipelineState(descriptor: terDesc)

        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .greater // Reversed-Z: closer fragments have larger NDC z
        ds.isDepthWriteEnabled = true
        depthState = device.makeDepthStencilState(descriptor: ds)

        let skyDS = MTLDepthStencilDescriptor()
        skyDS.depthCompareFunction = .always
        skyDS.isDepthWriteEnabled = false
        skyDepthState = device.makeDepthStencilState(descriptor: skyDS)
    }

    func updateState(camera: SVTCamera, tawsEnabled: Bool, aglFeet: Double, revision: Int) {
        self.camera = camera
        self.tawsEnabled = tawsEnabled
        self.aglFeet = aglFeet
        self.latestRevision = revision

        TerrainStore.shared.ensureRegion(around: camera.position, radiusNM: 30)

        let movedFar = meshAnchor.map { $0.distance(to: camera.position) > 0.6 } ?? true
        let tilesUpdated = revision != meshRevision
        if (movedFar || tilesUpdated) && !isBuildingMesh {
            rebuildMeshAsync(around: camera.position, revision: revision)
        }
    }

    private func rebuildMeshAsync(around anchor: GeoPoint, revision: Int) {
        guard let device else { return }
        isBuildingMesh = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let mesh = TerrainStore.shared.buildSVTMesh(anchor: anchor, gridCount: 100, radiusNM: 28.0)
            let vBuf = device.makeBuffer(bytes: mesh.vertices,
                                         length: mesh.vertices.count * MemoryLayout<TerrainStore.SVTVertex>.stride,
                                         options: .storageModeShared)
            let iBuf = device.makeBuffer(bytes: mesh.indices,
                                         length: mesh.indices.count * MemoryLayout<UInt32>.stride,
                                         options: .storageModeShared)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.vertexBuffer = vBuf
                self.indexBuffer = iBuf
                self.indexCount = mesh.indices.count
                self.meshAnchor = mesh.anchor
                self.meshHasRealTerrain = mesh.hasRealTerrain
                self.meshRevision = revision
                self.isBuildingMesh = false
            }
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        view.setNeedsDisplay()
    }

    func draw(in view: MTKView) {
        guard let camera,
              let commandQueue,
              let rpd = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cmd = commandQueue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) else { return }

        let anchor = meshAnchor ?? camera.position
        let (vp, camLocal) = camera.metalViewProjection(meshAnchor: anchor)
        let halfW = Float(camera.viewportWidth * 0.5)
        let halfH = Float(camera.viewportHeight * 0.5)
        // Garmin G500 TXi inhibits TAWS red/amber ground shading on the runway / low AGL
        // and smoothly blends it in above 150–350 ft AGL.
        let tawsWeight: Float = tawsEnabled ? Float(max(0.0, min(1.0, (aglFeet - 150.0) / 200.0))) : 0.0
        var uniforms = Uniforms(
            viewProj: vp,
            cameraAndAlt: SIMD4<Float>(camLocal.x, camLocal.y, camLocal.z, Float(camera.altitudeMeters * 3.28084)),
            attitudeAndFlags: SIMD4<Float>(Float(camera.pitch.radians), Float(camera.roll.radians),
                                           tawsWeight, meshHasRealTerrain ? 1.0 : 0.0),
            optics: SIMD4<Float>((Float(camera.viewportCenter.x) - halfW) / halfW,
                                 (halfH - Float(camera.viewportCenter.y)) / halfH,
                                 Float(camera.focalLen) / halfW,
                                 Float(camera.focalLen) / halfH)
        )

        // 1. Sky gradient pass
        if let skyPipeline, let skyDepthState {
            enc.setRenderPipelineState(skyPipeline)
            enc.setDepthStencilState(skyDepthState)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        // 2. 3D Terrain mesh pass (vertex buffer at slot 0, uniforms at slot 1 — never collide!)
        if meshHasRealTerrain,
           let terrainPipeline, let depthState,
           let vertexBuffer, let indexBuffer, indexCount > 0 {
            enc.setRenderPipelineState(terrainPipeline)
            enc.setDepthStencilState(depthState)
            enc.setCullMode(.none)
            enc.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: indexCount,
                                      indexType: .uint32, indexBuffer: indexBuffer, indexBufferOffset: 0)
        }

        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }

    // Compiled once at launch via Metal runtime compiler (zero external MetalToolchain dependency).
    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct SVTVertexIn {
        float3 position [[attribute(0)]];
        float3 normal   [[attribute(1)]];
    };

    struct SVTUniforms {
        float4x4 viewProj;
        float4   cameraAndAlt;
        float4   attitudeAndFlags;
        float4   optics;
    };

    struct SkyOut {
        float4 position [[position]];
        float2 ndc;
    };

    vertex SkyOut svtSkyVertex(uint vid [[vertex_id]]) {
        float2 pos[3] = {
            float2(-1.0, -1.0),
            float2( 3.0, -1.0),
            float2(-1.0,  3.0)
        };
        SkyOut out;
        out.position = float4(pos[vid], 0.0001, 1.0);
        out.ndc = pos[vid];
        return out;
    }

    fragment float4 svtSkyFragment(SkyOut in [[stage_in]],
                                   constant SVTUniforms& u [[buffer(0)]]) {
        float right2 = (in.ndc.x - u.optics.x) / u.optics.z;
        float up2    = (in.ndc.y - u.optics.y) / u.optics.w;

        float cR = cos(u.attitudeAndFlags.y);
        float sR = sin(u.attitudeAndFlags.y);
        float up1 = -right2 * sR + up2 * cR;

        float cP = cos(u.attitudeAndFlags.x);
        float sP = sin(u.attitudeAndFlags.x);
        float worldUp = 1.0 * sP + up1 * cP;
        float worldFwd = 1.0 * cP - up1 * sP;
        float elevAngle = atan2(worldUp, max(0.001, abs(worldFwd)));

        float3 skyHorizon = float3(0.45, 0.72, 0.96);
        float3 skyMid     = float3(0.14, 0.38, 0.78);
        float3 skyZenith  = float3(0.05, 0.14, 0.42);
        float3 groundBase = float3(0.24, 0.30, 0.18);

        if (elevAngle >= 0.0) {
            float t1 = saturate(elevAngle / 0.22);
            float t2 = saturate((elevAngle - 0.18) / 0.55);
            float3 col = mix(skyHorizon, skyMid, t1);
            col = mix(col, skyZenith, t2);
            return float4(col, 1.0);
        } else {
            float t = saturate(-elevAngle / 0.12);
            return float4(mix(skyHorizon, groundBase, t), 1.0);
        }
    }

    struct TerrainOut {
        float4 position [[position]];
        float3 worldNormal;
        float  elevMeters;
        float  distMeters;
    };

    vertex TerrainOut svtTerrainVertex(SVTVertexIn in [[stage_in]],
                                       constant SVTUniforms& u [[buffer(1)]]) {
        TerrainOut out;
        out.position = u.viewProj * float4(in.position, 1.0);
        out.worldNormal = in.normal;
        out.elevMeters = in.position.y;
        float2 dHoriz = in.position.xz - u.cameraAndAlt.xz;
        out.distMeters = length(dHoriz);
        return out;
    }

    fragment float4 svtTerrainFragment(TerrainOut in [[stage_in]],
                                       constant SVTUniforms& u [[buffer(0)]]) {
        float elevFt = in.elevMeters * 3.28084;
        float3 n = normalize(in.worldNormal);

        float3 lightDir = normalize(float3(-0.48, 0.76, 0.44));
        float ndotl = saturate(dot(n, lightDir));
        float shade = 0.52 + 0.54 * ndotl;

        float3 baseColor;
        bool isWater = (u.attitudeAndFlags.w > 0.5) && (in.elevMeters <= 0.45);

        if (isWater) {
            baseColor = float3(0.07, 0.24, 0.52);
        } else {
            float3 cLow    = float3(0.16, 0.36, 0.17);
            float3 cFoot   = float3(0.28, 0.44, 0.20);
            float3 cMid    = float3(0.45, 0.46, 0.24);
            float3 cHigh   = float3(0.55, 0.42, 0.25);
            float3 cMtn    = float3(0.48, 0.35, 0.24);
            float3 cPeak   = float3(0.68, 0.66, 0.64);

            if (elevFt < 1500.0) {
                baseColor = mix(cLow, cFoot, saturate(elevFt / 1500.0));
            } else if (elevFt < 3500.0) {
                baseColor = mix(cFoot, cMid, saturate((elevFt - 1500.0) / 2000.0));
            } else if (elevFt < 6500.0) {
                baseColor = mix(cMid, cHigh, saturate((elevFt - 3500.0) / 3000.0));
            } else if (elevFt < 10000.0) {
                baseColor = mix(cHigh, cMtn, saturate((elevFt - 6500.0) / 3500.0));
            } else {
                baseColor = mix(cMtn, cPeak, saturate((elevFt - 10000.0) / 3500.0));
            }

            float contour = abs(fract(elevFt / 500.0 + 0.5) - 0.5) * 2.0;
            float contourLine = smoothstep(0.92, 0.99, contour) * 0.08;
            baseColor = baseColor * shade + contourLine;

            float tawsWeight = u.attitudeAndFlags.z;
            if (tawsWeight > 0.01 && u.attitudeAndFlags.w > 0.5) {
                float relFt = elevFt - u.cameraAndAlt.w;
                if (relFt >= -100.0) {
                    baseColor = mix(baseColor, float3(0.88, 0.12, 0.10) * shade, 0.78 * tawsWeight);
                } else if (relFt >= -1000.0) {
                    float factor = smoothstep(-1000.0, -750.0, relFt) * 0.65 * tawsWeight;
                    baseColor = mix(baseColor, float3(0.92, 0.72, 0.06) * shade, factor);
                }
            }
        }

        float3 hazeColor = float3(0.45, 0.72, 0.96);
        float fog = smoothstep(18000.0, 48000.0, in.distMeters);
        float3 finalColor = mix(baseColor, hazeColor, fog * 0.96);
        return float4(finalColor, 1.0);
    }
    """
}
