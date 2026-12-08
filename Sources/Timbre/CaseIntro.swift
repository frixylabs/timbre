import AppKit
import SceneKit

/// The AirPods case for the launch intro: it rises, opens, the earbuds lift out
/// (drawn by the stage, clipped at the case's opening), then it drops away.
///
/// The case is modelled here, not taken from Apple: a hollow superellipsoid shell (a box
/// with soft squircle edges) split at the seam into a body and a hinged lid, in glossy
/// white, with the status light, speaker holes and lanyard loop. It exists only for
/// the intro's few seconds and is removed afterwards.
final class CaseIntroView: SCNView {
    /// When the lid starts opening and the earbuds start rising, after the intro starts.
    static let lidOpens = 0.7
    static let budsRise = 0.95
    /// When the case starts falling away, and when it's gone.
    static let caseLeaves = 1.75
    static let finished = 2.4
    /// The earbuds' size next to the case, so both are true to life: the case is about
    /// as wide as the two earbuds' picture.
    static let budsScale: CGFloat = 0.58

    /// Where the case's opening sits for earbuds that end up in `fit` (stage top-left
    /// coordinates): low enough that case and lifted earbuds are centred together.
    static func openingY(in fit: CGRect) -> CGFloat { fit.midY + fit.height * 0.05 }

    private let caseNode = SCNNode()
    private let hinge = SCNNode()
    private let shape = CaseShape()
    private var seamFraction: CGFloat?

    init() {
        super.init(frame: .zero, options: [SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue])
        backgroundColor = .clear
        antialiasingMode = .multisampling4X
        scene = makeScene()
        pointOfView = scene?.rootNode.childNode(withName: "camera", recursively: false)
        caseNode.opacity = 0
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Sizes the view for earbuds drawn in `fit` (stage top-left coordinates) and
    /// returns where the case's opening sits, so the earbuds can be clipped there.
    func place(below fit: CGRect, in stage: CGSize) -> CGFloat {
        // Wider than the case, with the camera further back, so nothing is clipped as it moves.
        let side = fit.width * 1.12
        let openingY = Self.openingY(in: fit)
        frame = CGRect(x: fit.midX - side / 2, y: 0, width: side, height: side)
        if seamFraction == nil {
            // Where the front of the seam projects, measured once with the case at rest.
            let seam = caseNode.convertPosition(SCNVector3(0, shape.seam, shape.c), to: nil)
            seamFraction = 1 - projectPoint(seam).y / side
        }
        // Move the view so the seam lands on `openingY` (stage is top-left, view frames bottom-left).
        let seamFromTop = side * (seamFraction ?? 0.4)
        frame.origin.y = stage.height - (openingY - seamFromTop) - side
        return openingY
    }

    /// Plays the case's part of the intro, starting after `delay` seconds.
    func play(delay: Double) {
        isPlaying = true
        let rise = SCNAction.group([
            .fadeIn(duration: 0.45),
            .move(by: SCNVector3(0, 26, 0), duration: 0.75),
            .rotateBy(x: -0.35, y: 0, z: 0, duration: 0.75),
        ])
        rise.timingMode = .easeOut
        caseNode.position.y -= 26
        caseNode.eulerAngles.x += 0.35
        let leave = SCNAction.group([.move(by: SCNVector3(0, -34, 0), duration: 0.6), .fadeOut(duration: 0.5)])
        leave.timingMode = .easeIn
        caseNode.runAction(.sequence([.wait(duration: delay), rise,
                                      .wait(duration: Self.caseLeaves - 0.75), leave]))
        let open = SCNAction.rotateTo(x: -1.85, y: 0, z: 0, duration: 0.45, usesShortestUnitArc: true)
        open.timingMode = .easeOut
        hinge.runAction(.sequence([.wait(duration: delay + Self.lidOpens), open]))
    }

    // MARK: Scene

    private func makeScene() -> SCNScene {
        let scene = SCNScene()
        let shell = Self.material(white: 0.95, roughness: 0.3, clearCoat: 0.7)
        let rim = Self.material(white: 0.95, roughness: 0.35, clearCoat: 0.3)
        let inside = Self.material(white: 0.93, roughness: 0.5)

        caseNode.addChildNode(SCNNode(geometry: shape.geometry(lid: false, materials: [shell, rim, inside])))
        // The earbuds' cavities: soft shade on the floor.
        for side in [-1.0, 1.0] {
            let cavity = SCNNode(geometry: SCNPlane(width: 17, height: 11))
            let shade = SCNMaterial()
            shade.lightingModel = .constant
            shade.diffuse.contents = Self.radialShade
            shade.blendMode = .multiply
            shade.writesToDepthBuffer = false
            cavity.geometry?.materials = [shade]
            cavity.eulerAngles.x = -.pi / 2
            cavity.position = SCNVector3(side * 12.5, shape.seam - shape.cavity + 0.02, 0.6)
            caseNode.addChildNode(cavity)
        }
        // The lid, hinged at the back of the seam, hollow underneath.
        hinge.position = SCNVector3(0, shape.seam, -shape.c * 0.9)
        let lid = SCNNode(geometry: shape.geometry(lid: true, materials: [shell, rim, inside]))
        lid.position = SCNVector3(0, -shape.seam + 0.12, shape.c * 0.9)
        hinge.addChildNode(lid)
        caseNode.addChildNode(hinge)
        // Status light on the front.
        let led = SCNNode(geometry: SCNSphere(radius: 0.5))
        let glow = SCNMaterial()
        glow.lightingModel = .constant
        glow.diffuse.contents = NSColor(red: 0.3, green: 0.9, blue: 0.45, alpha: 1)
        led.geometry?.materials = [glow]
        led.position = SCNVector3(-6, 1.5, shape.c - 0.05)
        caseNode.addChildNode(led)
        // Speaker holes on the right end, ringed in metal, and the lanyard loop below them.
        let dark = Self.material(white: 0.12, roughness: 0.6)
        let steel = Self.material(white: 0.78, roughness: 0.22, metalness: 1)
        for offset in [3.0, -0.4] {
            let hole = SCNNode(geometry: SCNCylinder(radius: 1.1, height: 0.6))
            hole.geometry?.materials = [dark]
            hole.eulerAngles.z = .pi / 2
            hole.position = SCNVector3(shape.a - 0.15, shape.seam - 9 + offset, 2.5)
            caseNode.addChildNode(hole)
            let ring = SCNNode(geometry: SCNTorus(ringRadius: 1.3, pipeRadius: 0.24))
            ring.geometry?.materials = [steel]
            ring.eulerAngles.z = .pi / 2
            ring.position = SCNVector3(shape.a - 0.05, shape.seam - 9 + offset, 2.5)
            caseNode.addChildNode(ring)
        }
        let loop = SCNNode(geometry: SCNTorus(ringRadius: 2.0, pipeRadius: 0.45))
        loop.geometry?.materials = [steel]
        loop.eulerAngles.x = .pi / 2
        loop.position = SCNVector3(shape.a - 0.6, -shape.b + 9, -2.5)
        caseNode.addChildNode(loop)
        // From the front and a little above, turned to show its right side.
        caseNode.eulerAngles = SCNVector3(0.36, -0.5, 0.03)
        scene.rootNode.addChildNode(caseNode)

        // Studio lighting: a bright soft top with two softboxes and a grey floor for the
        // reflections, a large key light from the upper left and a gentle fill.
        let size = 256
        let environment = NSImage(size: NSSize(width: size * 2, height: size))
        environment.lockFocus()
        NSGradient(colors: [.white, NSColor(white: 0.93, alpha: 1), NSColor(white: 0.5, alpha: 1)], atLocations: [0, 0.45, 1],
                   colorSpace: .deviceGray)?.draw(in: NSRect(x: 0, y: 0, width: size * 2, height: size), angle: -90)
        NSColor.white.setFill()
        for x in [size / 4, size * 5 / 4] {
            NSBezierPath(roundedRect: NSRect(x: x, y: size * 2 / 3, width: size / 2, height: size / 6), xRadius: 10, yRadius: 10).fill()
        }
        environment.unlockFocus()
        scene.lightingEnvironment.contents = environment
        scene.lightingEnvironment.intensity = 0.95
        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .area
        key.light?.areaExtents = simd_float3(80, 80, 1)
        key.light?.intensity = 1400
        key.position = SCNVector3(-60, 120, 120)
        key.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(key)
        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light?.type = .directional
        fill.light?.intensity = 120
        fill.eulerAngles = SCNVector3(-0.2, 0.9, 0)
        scene.rootNode.addChildNode(fill)

        let camera = SCNNode()
        camera.name = "camera"
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 20
        camera.camera?.zNear = 1
        camera.camera?.zFar = 1000
        camera.camera?.wantsHDR = true
        camera.camera?.exposureOffset = 0.15
        camera.camera?.bloomIntensity = 0
        camera.position = SCNVector3(0, 0, 320)
        scene.rootNode.addChildNode(camera)
        return scene
    }

    private static func material(white: CGFloat, roughness: CGFloat, clearCoat: CGFloat = 0, metalness: CGFloat = 0) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = NSColor(white: white, alpha: 1)
        material.roughness.contents = roughness
        material.metalness.contents = metalness
        material.clearCoat.contents = clearCoat
        material.clearCoatRoughness.contents = 0.05
        return material
    }

    /// A soft dark spot that fades out at its edge, multiplied onto the cavity floor.
    private static let radialShade: NSImage = {
        let image = NSImage(size: NSSize(width: 128, height: 128))
        image.lockFocus()
        NSGradient(colors: [NSColor(white: 0.55, alpha: 1), .white])?
            .draw(in: NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: 128, height: 128)), relativeCenterPosition: .zero)
        image.unlockFocus()
        return image
    }()
}

/// An AirPods Pro case (60.6 × 45.2 × 21.7 mm): a superellipsoid, a box with soft
/// squircle edges, (|x/a|^(2/e2) + |z/c|^(2/e2))^(e2/e1) + |y/b|^(2/e1) = 1, split at the
/// seam into a body and a lid. Both are hollow: a rim at the seam, an inner wall, and a
/// floor (body) or ceiling (lid), so the open case looks like the real one.
struct CaseShape {
    var a = 30.3, b = 22.6, c = 10.85
    /// Vertical and horizontal squareness: smaller is boxier.
    var e1 = 0.38, e2 = 0.5
    /// Height of the seam above the centre, the shell's thickness, and how deep each half is inside.
    var seam = 8.6, wall = 1.3, cavity = 4.5, lidCavity = 3.0

    private func signedPower(_ v: Double, _ p: Double) -> Double { copysign(pow(abs(v), p), v) }

    private func surface(_ eta: Double, _ omega: Double) -> SCNVector3 {
        let ce = cos(eta)
        return SCNVector3(a * signedPower(ce, e1) * signedPower(cos(omega), e2),
                          b * signedPower(sin(eta), e1),
                          c * signedPower(ce, e1) * signedPower(sin(omega), e2))
    }

    private var seamEta: Double { asin(min(1, pow(seam / b, 1 / e1))) }

    /// The outline at the seam, moved in by `inset`.
    private func outline(inset: Double, y: Double, segments: Int) -> [SCNVector3] {
        let k = pow(cos(seamEta), e1)
        return (0..<segments).map { j in
            let omega = 2 * .pi * Double(j) / Double(segments)
            return SCNVector3((a * k - inset) * signedPower(cos(omega), e2), y, (c * k - inset) * signedPower(sin(omega), e2))
        }
    }

    private static func normalized(_ p: SCNVector3) -> SCNVector3 {
        let length = sqrt(p.x * p.x + p.y * p.y + p.z * p.z)
        return length < 1e-9 ? p : SCNVector3(p.x / length, p.y / length, p.z / length)
    }

    /// The body (below the seam) or the lid (above). Materials: outer shell, rim and inner wall, floor or ceiling.
    func geometry(lid: Bool, materials: [SCNMaterial], rings: Int = 70, segments: Int = 200) -> SCNGeometry {
        var vertices: [SCNVector3] = [], normals: [SCNVector3] = []
        var parts: [[Int32]] = [[], [], []]
        func add(_ p: SCNVector3, _ n: SCNVector3) -> Int32 { vertices.append(p); normals.append(n); return Int32(vertices.count - 1) }
        func band(_ r0: [Int32], _ r1: [Int32], part: Int, flip: Bool) {
            for j in 0..<r0.count {
                let a0 = r0[j], a1 = r0[(j + 1) % r0.count], b0 = r1[j], b1 = r1[(j + 1) % r1.count]
                parts[part] += flip ? [a0, a1, b0, a1, b1, b0] : [a0, b0, a1, a1, b0, b1]
            }
        }
        let from = lid ? seamEta : -.pi / 2, to = lid ? .pi / 2 : seamEta
        func eta(_ i: Int) -> Double { from + (to - from) * Double(i) / Double(rings) }
        func omega(_ j: Int) -> Double { 2 * .pi * Double(j) / Double(segments) }
        // The outer shell, with normals from neighbouring points (straight up or down at the poles).
        var grid: [[Int32]] = []
        for i in 0...rings {
            grid.append((0..<segments).map { j in
                let up = surface(eta(min(rings, i + 1)), omega(j)), down = surface(eta(max(0, i - 1)), omega(j))
                let left = surface(eta(i), omega(j - 1)), right = surface(eta(i), omega(j + 1))
                let du = SCNVector3(up.x - down.x, up.y - down.y, up.z - down.z)
                let dv = SCNVector3(right.x - left.x, right.y - left.y, right.z - left.z)
                var normal = Self.normalized(SCNVector3(-(du.y * dv.z - du.z * dv.y), -(du.z * dv.x - du.x * dv.z), -(du.x * dv.y - du.y * dv.x)))
                if abs(du.x) + abs(du.y) + abs(du.z) < 1e-9 || normal.x.isNaN { normal = SCNVector3(0, eta(i) > 0 ? 1 : -1, 0) }
                return add(surface(eta(i), omega(j)), normal)
            })
        }
        for i in 0..<rings { band(grid[i], grid[i + 1], part: 0, flip: false) }
        // The opening: rim, inner wall, then the floor or ceiling.
        let y = surface(seamEta, 0).y
        let facing: CGFloat = lid ? -1 : 1
        let rimOuter = outline(inset: 0, y: y, segments: segments).map { add($0, SCNVector3(0, facing, 0)) }
        let inner = outline(inset: wall, y: y, segments: segments)
        band(rimOuter, inner.map { add($0, SCNVector3(0, facing, 0)) }, part: 1, flip: lid)
        let depth = lid ? lidCavity : -cavity
        func inward(_ p: SCNVector3) -> SCNVector3 { Self.normalized(SCNVector3(-p.x / (a * a), 0, -p.z / (c * c))) }
        band(inner.map { add($0, inward($0)) }, inner.map { add(SCNVector3($0.x, $0.y + depth, $0.z), inward($0)) }, part: 1, flip: !lid)
        let floor = inner.map { add(SCNVector3($0.x, $0.y + depth, $0.z), SCNVector3(0, facing, 0)) }
        let center = add(SCNVector3(0, y + depth, 0), SCNVector3(0, facing, 0))
        for j in 0..<segments {
            let p = floor[j], q = floor[(j + 1) % segments]
            parts[2] += lid ? [center, p, q] : [center, q, p]
        }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals)],
                                   elements: parts.map { SCNGeometryElement(indices: $0, primitiveType: .triangles) })
        geometry.materials = materials
        return geometry
    }
}
