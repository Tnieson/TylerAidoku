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
    private var uniformBuffer: MTLBuffer?
    private var progress: Float = 0
    private var direction: Float = 1
    private var radius: Float = 0.12
    private var settleAnimator: UIViewPropertyAnimator?
    private var uniforms = Uniforms(
        progress: SIMD4<Float>(0, 1, 1, 0),
        geometry: SIMD4<Float>(0.12, 1, 0, 0)
    )

    /// Called after a completed turn. A value of true means forward.
    var onPageTurn: ((Bool) -> Void)?

    var pageImage: UIImage? {
        didSet { frontTexture = makeTexture(from: pageImage) }
    }

    var backPageImage: UIImage? {
        didSet { backTexture = makeTexture(from: backPageImage) }
    }

    /// Allows the host reader to replace both sides of the rendered sheet together.
    func setPageImages(front: UIImage?, back: UIImage?) {
        pageImage = front
        backPageImage = back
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
        settleAnimator?.stopAnimation(true)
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
           let fragment = library.makeFunction(name: "pageCurlFragment") {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = colorPixelFormat
            pipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
        }

        uniformBuffer = device.makeBuffer(
            length: MemoryLayout<Uniforms>.stride,
            options: .storageModeShared
        )

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
    }

    func setCurl(progress: CGFloat, forward: Bool) {
        settleAnimator?.stopAnimation(true)
        self.progress = Float(min(max(progress, 0), 1))
        direction = forward ? 1 : -1
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)

        switch gesture.state {
        case .began:
            settleAnimator?.stopAnimation(true)
            progress = 0
        case .changed:
            guard abs(translation.x) > abs(translation.y) else { return }
            let forward = translation.x < 0
            direction = forward ? 1 : -1
            progress = Float(min(abs(translation.x) / max(bounds.width, 1), 1))
        case .ended:
            let velocity = gesture.velocity(in: self).x
            let velocityCompletes = direction > 0 ? velocity < -450 : velocity > 450
            settleCurl(completing: progress > 0.32 || velocityCompletes)
        case .cancelled, .failed:
            settleCurl(completing: false)
        default:
            break
        }
    }

    private func settleCurl(completing: Bool) {
        settleAnimator?.stopAnimation(true)
        let target: CGFloat = completing ? 1 : 0
        let distance = abs(CGFloat(progress) - target)
        let duration = max(0.12, min(0.34, 0.34 * distance))
        let forward = direction > 0

        let animator = UIViewPropertyAnimator(duration: duration, curve: .easeOut) { [weak self] in
            self?.progress = Float(target)
        }
        settleAnimator = animator
        animator.addCompletion { [weak self] position in
            guard let self, position == .end else { return }
            if completing {
                self.onPageTurn?(forward)
            }
            self.progress = 0
            self.settleAnimator = nil
        }
        animator.startAnimation()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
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
        encoder.setRenderPipelineState(pipeline)
        encoder.setFrontFacing(.clockwise)
        encoder.setVertexBuffer(uniformBuffer, offset: 0, index: 0)
        encoder.setFragmentTexture(frontTexture, index: 0)
        encoder.setFragmentTexture(backTexture ?? frontTexture, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: gridColumns * gridRows * 6)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
}
