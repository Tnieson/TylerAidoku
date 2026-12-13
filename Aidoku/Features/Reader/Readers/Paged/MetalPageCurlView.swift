//
//  MetalPageCurlView.swift
//  Aidoku
//
//  An isolated Metal page-curl surface. Reader navigation is connected in a
//  later integration step so the production reader remains safe meanwhile.
//

import Metal
import MetalKit
import UIKit

final class MetalPageCurlView: MTKView, MTKViewDelegate, UIGestureRecognizerDelegate {
    private struct Uniforms {
        var progress: SIMD4<Float>
        var geometry: SIMD4<Float>
    }

    private let gridColumns = 120
    private let gridRows = 180
    private var pipeline: MTLRenderPipelineState?
    private var commandQueue: MTLCommandQueue?
    private var frontTexture: MTLTexture?
    private var backTexture: MTLTexture?
    private var underPageTexture: MTLTexture?
    private var forwardUnderPageTexture: MTLTexture?
    private var backwardUnderPageTexture: MTLTexture?
    private var blankBackTexture: MTLTexture?
    private var backgroundPipeline: MTLRenderPipelineState?
    private var uniformBuffer: MTLBuffer?
    private var progress: Float = 0
    private var direction: Float = 1
    private var radius: Float = 0.12
    private var settleDisplayLink: CADisplayLink?
    private var settleStartTime: CFTimeInterval = 0
    private var settleStartProgress: Float = 0
    private var settleTargetProgress: Float = 0
    private var settleDuration: CFTimeInterval = 0
    private var settleCompletes = false
    private weak var gestureHostView: UIView?
    private var uniforms = Uniforms(
        progress: SIMD4<Float>(0, 1, 1, 0),
        geometry: SIMD4<Float>(0.12, 1, 0, 0)
    )

    /// Called after a completed turn. A value of true means forward.
    var onPageTurn: ((Bool) -> Void)?
    var onCurlBegan: ((Bool) -> Void)?
    var onCurlFinished: (() -> Void)?
    var canTurn: ((Bool) -> Bool)?

    override var isHidden: Bool {
        didSet { isPaused = isHidden }
    }
    var forwardUnderPageImage: UIImage? {
        didSet { forwardUnderPageTexture = makeTexture(from: forwardUnderPageImage) }
    }
    var backwardUnderPageImage: UIImage? {
        didSet { backwardUnderPageTexture = makeTexture(from: backwardUnderPageImage) }
    }

    /// Installs the drag recognizer on the host reader so normal taps/zoom remain available at rest.
    func installGesture(on hostView: UIView) {
        guard gestureHostView !== hostView else { return }
        gestureHostView = hostView
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        hostView.addGestureRecognizer(pan)
    }

    var pageImage: UIImage? {
        didSet { frontTexture = makeTexture(from: pageImage) }
    }

    var backPageImage: UIImage? {
        didSet { backTexture = makeTexture(from: backPageImage) }
    }

    /// The next page or spread shown beneath the curling sheet.
    var underPageImage: UIImage? {
        didSet { underPageTexture = makeTexture(from: underPageImage) }
    }

    /// Allows the host reader to replace both sides of the rendered sheet together.
    func setPageImages(front: UIImage?, back: UIImage?) {
        pageImage = front
        backPageImage = back
    }

    /// Combines two page images into one sheet so the center gutter travels with the curl.
    /// The first image is placed on the left and the second on the right.
    func setSpreadImages(first: UIImage?, second: UIImage?, underPage: UIImage? = nil, gutter: CGFloat = 12) {
        guard let first, let second else {
            setPageImages(front: first ?? second, back: nil)
            underPageImage = underPage
            return
        }

        let gap = max(0, gutter)
        let size = CGSize(
            width: first.size.width + gap + second.size.width,
            height: max(first.size.height, second.size.height)
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let spread = renderer.image { context in
            UIColor.white.setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: size))

            let firstRect = CGRect(
                x: 0,
                y: (size.height - first.size.height) / 2,
                width: first.size.width,
                height: first.size.height
            )
            let secondRect = CGRect(
                x: first.size.width + gap,
                y: (size.height - second.size.height) / 2,
                width: second.size.width,
                height: second.size.height
            )
            first.draw(in: firstRect)
            second.draw(in: secondRect)
        }

        // A blank reverse side is intentional for the first prototype.
        let blankBack = renderer.image { context in
            UIColor.white.setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: size))
        }
        setPageImages(front: spread, back: blankBack)
        underPageImage = underPage
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        configureMetal()
    }

    override init(frame: CGRect, device: MTLDevice?) {
        super.init(frame: frame, device: device ?? MTLCreateSystemDefaultDevice())
        configureMetal()
    }

    deinit {
        settleDisplayLink?.invalidate()
        settleDisplayLink = nil
    }

    private func configureMetal() {
        guard let device else { return }
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = false
        isPaused = false
        enableSetNeedsDisplay = false
        preferredFramesPerSecond = 60
        delegate = self
        commandQueue = device.makeCommandQueue()

        if let library = device.makeDefaultLibrary(),
           let vertex = library.makeFunction(name: "pageCurlVertex"),
           let fragment = library.makeFunction(name: "pageCurlFragment"),
           let backgroundVertex = library.makeFunction(name: "pageBackgroundVertex"),
           let backgroundFragment = library.makeFunction(name: "pageBackgroundFragment") {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = colorPixelFormat
            pipeline = try? device.makeRenderPipelineState(descriptor: descriptor)

            let backgroundDescriptor = MTLRenderPipelineDescriptor()
            backgroundDescriptor.vertexFunction = backgroundVertex
            backgroundDescriptor.fragmentFunction = backgroundFragment
            backgroundDescriptor.colorAttachments[0].pixelFormat = colorPixelFormat
            backgroundPipeline = try? device.makeRenderPipelineState(descriptor: backgroundDescriptor)
        }

        let blankImage = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { context in
            UIColor.white.setFill()
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        blankBackTexture = makeTexture(from: blankImage)

        uniformBuffer = device.makeBuffer(
            length: MemoryLayout<Uniforms>.stride,
            options: .storageModeShared
        )

    }

    func setCurl(progress: CGFloat, forward: Bool) {
        settleDisplayLink?.invalidate()
        settleDisplayLink = nil
        self.progress = Float(min(max(progress, 0), 1))
        direction = forward ? 1 : -1
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let host = gesture.view ?? gestureHostView ?? self
        let translation = gesture.translation(in: host)

        switch gesture.state {
        case .began:
            settleDisplayLink?.invalidate()
            settleDisplayLink = nil
            progress = 0
        case .changed:
            guard abs(translation.x) > abs(translation.y) else { return }
            let forward = translation.x < 0
            let changedDirection: Float = forward ? 1 : -1
            if progress == 0 || direction != changedDirection {
                direction = changedDirection
                onCurlBegan?(forward)
            }
            isHidden = false
            progress = Float(min(abs(translation.x) / max(host.bounds.width, 1), 1))
        case .ended:
            let velocity = gesture.velocity(in: host).x
            let velocityCompletes = direction > 0 ? velocity < -450 : velocity > 450
            settleCurl(completing: progress > 0.32 || velocityCompletes)
        case .cancelled, .failed:
            settleCurl(completing: false)
        default:
            break
        }
    }

    private func settleCurl(completing: Bool) {
        settleDisplayLink?.invalidate()
        settleDisplayLink = nil
        let target: CGFloat = completing ? 1 : 0
        let distance = abs(CGFloat(progress) - target)
        let duration = max(0.12, min(0.34, 0.34 * distance))
        settleStartTime = CACurrentMediaTime()
        settleStartProgress = progress
        settleTargetProgress = Float(target)
        settleDuration = duration
        settleCompletes = completing
        settleDisplayLink = CADisplayLink(target: self, selector: #selector(updateSettleAnimation))
        settleDisplayLink?.add(to: .main, forMode: .common)
    }

    @objc private func updateSettleAnimation() {
        let elapsed = CACurrentMediaTime() - settleStartTime
        let fraction = Float(min(elapsed / settleDuration, 1))
        let eased = 1 - pow(1 - fraction, 3)
        progress = settleStartProgress + (settleTargetProgress - settleStartProgress) * eased

        guard fraction >= 1 else { return }
        settleDisplayLink?.invalidate()
        settleDisplayLink = nil
        if settleCompletes {
            onPageTurn?(direction > 0)
        }
        progress = 0
        isHidden = true
        onCurlFinished?()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if let scrollView = otherGestureRecognizer.view as? UIScrollView, scrollView.zoomScale <= 1.01 {
            return true
        }
        return false
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: pan.view ?? self)
        guard abs(velocity.x) > abs(velocity.y) else { return false }
        let physicalForward = velocity.x < 0
        return canTurn?(physicalForward) ?? true
    }

    private func makeTexture(from image: UIImage?) -> MTLTexture? {
        guard let image, let device, let cgImage = image.cgImage else { return nil }
        let loader = MTKTextureLoader(device: device)
        return try? loader.newTexture(cgImage: cgImage, options: [
            .SRGB: false,
            .textureUsage: MTLTextureUsage.shaderRead.rawValue,
            .textureStorageMode: MTLStorageMode.private.rawValue
        ])
    }

    func draw(in view: MTKView) {
        guard let drawable = currentDrawable,
              let descriptor = currentRenderPassDescriptor,
              let commandQueue,
              let pipeline,
              let uniformBuffer,
              let frontTexture else { return }

        uniforms.progress = SIMD4<Float>(progress, direction, 1, 0)
        uniforms.geometry = SIMD4<Float>(radius, Float(gridColumns), Float(gridRows), 0)
        memcpy(uniformBuffer.contents(), &uniforms, MemoryLayout<Uniforms>.stride)

        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        let activeUnderPageTexture = direction > 0
            ? (forwardUnderPageTexture ?? underPageTexture)
            : (backwardUnderPageTexture ?? underPageTexture)
        if let underPageTexture = activeUnderPageTexture, let backgroundPipeline {
            encoder.setRenderPipelineState(backgroundPipeline)
            encoder.setVertexBuffer(uniformBuffer, offset: 0, index: 0)
            encoder.setFragmentTexture(underPageTexture, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }

        encoder.setRenderPipelineState(pipeline)
        encoder.setFrontFacing(.clockwise)
        encoder.setVertexBuffer(uniformBuffer, offset: 0, index: 0)
        encoder.setFragmentBuffer(uniformBuffer, offset: 0, index: 0)
        encoder.setFragmentTexture(frontTexture, index: 0)
        encoder.setFragmentTexture(backTexture ?? blankBackTexture ?? frontTexture, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: gridColumns * gridRows * 6)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
}
