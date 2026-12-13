//
//  MetalPageCurlView.swift
//  Aidoku
//
//  A standalone Metal page-curl surface. This is intentionally isolated from
//  the production reader until gesture, rendering, and spread behavior are tested.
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
    private var isDragging = false
    private var dragStart: CGPoint = .zero
    private var uniforms = Uniforms(
        progress: SIMD4<Float>(0, 1, 0, 0),
        geometry: SIMD4<Float>(0.12, 1, 0, 0)
    )

    var onPageTurn: ((Bool) -> Void)?

    var pageImage: UIImage? {
        didSet { frontTexture = makeTexture(from: pageImage) }
    }

    var backPageImage: UIImage? {
        didSet { backTexture = makeTexture(from: backPageImage) }
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        configureMetal()
    }

    override init(frame: CGRect, device: MTLDevice?) {
        super.init(frame: frame, device: device ?? MTLCreateSystemDefaultDevice())
        configureMetal()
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

        let library = device.makeDefaultLibrary()
        if let vertex = library?.makeFunction(name: "pageCurlVertex"),
           let fragment = library?.makeFunction(name: "pageCurlFragment") {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = colorPixelFormat
            pipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
        }

        uniformBuffer = device.makeBuffer(length: MemoryLayout<Uniforms>.stride, options: .storageModeShared)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        addGestureRecognizer(pan)
    }

    func setCurl(progress: CGFloat, forward: Bool) {
        self.progress = Float(min(max(progress, 0), 1))
        direction = forward ? 1 : -1
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)
        switch gesture.state {
        case .began:
            isDragging = true
            dragStart = gesture.location(in: self)
            direction = translation.x <= 0 ? 1 : -1
        case .changed:
            let distance = abs(translation.x)
            setCurl(progress: distance / max(bounds.width, 1), forward: translation.x <= 0)
        case .ended, .cancelled, .failed:
            isDragging = false
            let velocity = gesture.velocity(in: self).x
            let completed = progress > 0.35 || (direction > 0 ? velocity < -450 : velocity > 450)
            if completed {
                onPageTurn?(direction > 0)
            }
            progress = 0
            setNeedsDisplay()
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    private func makeTexture(from image: UIImage?) -> MTLTexture? {
        guard let image, let device else { return nil }
        let loader = MTKTextureLoader(device: device)
        guard let cgImage = image.cgImage else { return nil }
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

        uniforms.progress = SIMD4<Float>(progress, direction, Float(bounds.width / max(bounds.height, 1)), 0)
        uniforms.geometry = SIMD4<Float>(radius, Float(gridColumns), Float(gridRows), 0)
        memcpy(uniformBuffer.contents(), &uniforms, MemoryLayout<Uniforms>.stride)

        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.setRenderPipelineState(pipeline)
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
