//
//  CenterSpineRendererView.swift
//  Aidoku
//
//  Experimental, isolated two-leaf page-curl renderer.
//  This view is not connected to the production reader yet.
//

import MetalKit
import UIKit

/// A prototype renderer for a fixed-spine, two-page reading surface.
///
/// Each page is drawn as its own mesh and responds only to gestures that begin
/// on that page. The center gutter is part of the view background, not either
/// page mesh, so it remains stationary while a leaf curls.
final class CenterSpineRendererView: MTKView, MTKViewDelegate, UIGestureRecognizerDelegate {
    private struct Vertex {
        var position: SIMD2<Float>
        var textureCoordinate: SIMD2<Float>
    }

    private struct Uniforms {
        var pageOrigin: Float
        var pageWidth: Float
        var pageHeight: Float
        var progress: Float
        var direction: Float
        var gutter: Float
        var curlFromLeft: Float
        var padding: Float = 0
    }

    private let meshColumns = 48
    private let meshRows = 32
    private let gutterWidth: CGFloat = 12

    private var pipelineState: MTLRenderPipelineState?
    private var commandQueue: MTLCommandQueue?
    private let spineShadow = CAGradientLayer()
    private var indexBuffer: MTLBuffer?
    private var indexCount = 0
    private var pageTextures: [MTLTexture?] = [nil, nil]
    private var pageBackTextures: [MTLTexture?] = [nil, nil]
    private var blankBackTexture: MTLTexture?
    private var curlProgress: [Float] = [0, 0]
    private var curlDirection: [Float] = [-1, 1]
    private var activePage: Int?
    private var dragStartProgress: Float = 0
    private var animationDisplayLink: CADisplayLink?
    private var animationPage: Int?
    private var animationStartTime: CFTimeInterval = 0
    private var animationStartProgress: Float = 0
    private var animationTargetProgress: Float = 0
    private var animationCompletesTurn = false
    private var animationTurnDirection = false

    /// Called after a drag crosses the page-turn threshold.
    /// The first argument is 0 for the left leaf and 1 for the right leaf.
    /// The second argument is true for a drag toward the right.
    var onPageTurn: ((Int, Bool) -> Void)?

    override init(frame: CGRect, device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        super.init(frame: frame, device: device)
        configureRenderer()
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        configureRenderer()
    }

    private func configureRenderer() {
        backgroundColor = .black
        clearColor = MTLClearColor(red: 0.055, green: 0.045, blue: 0.04, alpha: 1)
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = true
        isPaused = true
        enableSetNeedsDisplay = true
        delegate = self

        spineShadow.colors = [
            UIColor.black.withAlphaComponent(0.34).cgColor,
            UIColor.black.withAlphaComponent(0.08).cgColor,
            UIColor.black.withAlphaComponent(0.34).cgColor
        ]
        spineShadow.locations = [0, 0.5, 1]
        spineShadow.startPoint = CGPoint(x: 0, y: 0.5)
        spineShadow.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(spineShadow)

        guard let device else { return }
        commandQueue = device.makeCommandQueue()
        blankBackTexture = Self.makeBlankPaperTexture(device: device)
        pageBackTextures = [blankBackTexture, blankBackTexture]
        buildIndexBuffer(device: device)
        buildPipeline(device: device)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        addGestureRecognizer(pan)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        spineShadow.frame = CGRect(
            x: bounds.midX - gutterWidth / 2,
            y: 0,
            width: gutterWidth,
            height: bounds.height
        )
    }

    private static func makeBlankPaperTexture(device: MTLDevice) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        var paper: [UInt8] = [240, 237, 228, 255]
        texture.replace(
            region: MTLRegionMake2D(0, 0, 1, 1),
            mipmapLevel: 0,
            withBytes: &paper,
            bytesPerRow: 4
        )
        return texture
    }

    /// Supplies the current facing pages. Images are uploaded as Metal textures.
    func setPages(left: UIImage, right: UIImage) {
        guard let device else { return }
        let loader = MTKTextureLoader(device: device)
        let options: [MTKTextureLoader.Option: Any] = [
            .SRGB: false,
            .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
            .origin: MTKTextureLoader.Origin.topLeft
        ]
        guard let leftCGImage = left.cgImage, let rightCGImage = right.cgImage else {
            pageTextures = [nil, nil]
            pageBackTextures = [blankBackTexture, blankBackTexture]
            setNeedsDisplay()
            return
        }
        pageTextures[0] = try? loader.newTexture(cgImage: leftCGImage, options: options)
        pageTextures[1] = try? loader.newTexture(cgImage: rightCGImage, options: options)
        pageBackTextures = [blankBackTexture, blankBackTexture]
        setNeedsDisplay()
    }

    /// Supplies the reverse-side artwork for each physical page leaf.
    /// Pass nil when the reverse side is blank paper.
    func setPageBacks(left: UIImage?, right: UIImage?) {
        guard let device else { return }
        let loader = MTKTextureLoader(device: device)
        let options: [MTKTextureLoader.Option: Any] = [
            .SRGB: false,
            .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
            .origin: MTKTextureLoader.Origin.topLeft
        ]
        pageBackTextures[0] = left?.cgImage.flatMap { try? loader.newTexture(cgImage: $0, options: options) } ?? blankBackTexture
        pageBackTextures[1] = right?.cgImage.flatMap { try? loader.newTexture(cgImage: $0, options: options) } ?? blankBackTexture
        setNeedsDisplay()
    }

    func setPageTextures(left: MTLTexture?, right: MTLTexture?) {
        animationDisplayLink?.invalidate()
        animationDisplayLink = nil
        pageTextures = [left, right]
        pageBackTextures = [blankBackTexture, blankBackTexture]
        setNeedsDisplay()
    }

    func setPageTextures(
        left: MTLTexture?,
        leftBack: MTLTexture?,
        right: MTLTexture?,
        rightBack: MTLTexture?
    ) {
        animationDisplayLink?.invalidate()
        animationDisplayLink = nil
        pageTextures = [left, right]
        pageBackTextures = [leftBack ?? blankBackTexture, rightBack ?? blankBackTexture]
        setNeedsDisplay()
    }

    private func buildIndexBuffer(device: MTLDevice) {
        var indices: [UInt16] = []
        for row in 0..<meshRows {
            for column in 0..<meshColumns {
                let topLeft = UInt16(row * (meshColumns + 1) + column)
                let topRight = topLeft + 1
                let bottomLeft = topLeft + UInt16(meshColumns + 1)
                let bottomRight = bottomLeft + 1
                indices.append(contentsOf: [
                    topLeft, bottomLeft, topRight,
                    topRight, bottomLeft, bottomRight
                ])
            }
        }
        indexCount = indices.count
        indexBuffer = device.makeBuffer(
            bytes: indices,
            length: indices.count * MemoryLayout<UInt16>.stride,
            options: .storageModeShared
        )
    }

    private func buildPipeline(device: MTLDevice) {
        guard
            let library = device.makeDefaultLibrary(),
            let vertexFunction = library.makeFunction(name: "centerSpineVertex"),
            let fragmentFunction = library.makeFunction(name: "centerSpineFragment")
        else { return }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = colorPixelFormat

        let vertexDescriptor = MTLVertexDescriptor()
        vertexDescriptor.attributes[0].format = .float2
        vertexDescriptor.attributes[0].offset = MemoryLayout<Vertex>.offset(of: \.position) ?? 0
        vertexDescriptor.attributes[0].bufferIndex = 0
        vertexDescriptor.attributes[1].format = .float2
        vertexDescriptor.attributes[1].offset = MemoryLayout<Vertex>.offset(of: \.textureCoordinate) ?? 8
        vertexDescriptor.attributes[1].bufferIndex = 0
        vertexDescriptor.layouts[0].stride = MemoryLayout<Vertex>.stride
        descriptor.vertexDescriptor = vertexDescriptor

        pipelineState = try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    private func makeVertices() -> [Vertex] {
        var vertices: [Vertex] = []
        vertices.reserveCapacity((meshColumns + 1) * (meshRows + 1))
        for row in 0...meshRows {
            let v = Float(row) / Float(meshRows)
            for column in 0...meshColumns {
                let u = Float(column) / Float(meshColumns)
                vertices.append(Vertex(position: SIMD2(u, v), textureCoordinate: SIMD2(u, v)))
            }
        }
        return vertices
    }

    func draw(in view: MTKView) {
        guard
            let device,
            let commandQueue,
            let commandBuffer = commandQueue.makeCommandBuffer(),
            let renderPass = currentRenderPassDescriptor,
            let drawable = currentDrawable,
            let pipelineState,
            let indexBuffer
        else { return }

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass) else { return }
        encoder.setRenderPipelineState(pipelineState)
        encoder.setCullMode(.none)

        for pageIndex in 0..<2 {
            guard let texture = pageTextures[pageIndex] else { continue }
            let vertices = makeVertices()
            guard let vertexBuffer = device.makeBuffer(
                bytes: vertices,
                length: vertices.count * MemoryLayout<Vertex>.stride,
                options: .storageModeShared
            ) else { continue }

            let gutter = Float(min(gutterWidth / max(bounds.width, 1), 0.08))
            let leafSpan = 1 - gutter
            let leafCenter: Float = pageIndex == 0 ? (-1 - gutter) / 2 : (gutter + 1) / 2
            let leafAspect = Float(max(bounds.width / 2, 1) / max(bounds.height, 1))
            let imageAspect = Float(texture.width) / Float(max(texture.height, 1))
            let widthScale = min(1, imageAspect / max(leafAspect, 0.001))
            let heightScale = min(1, leafAspect / max(imageAspect, 0.001))
            let pageWidth = leafSpan * widthScale
            let origin = leafCenter - pageWidth / 2
            var uniforms = Uniforms(
                pageOrigin: origin,
                pageWidth: pageWidth,
                pageHeight: heightScale,
                progress: curlProgress[pageIndex],
                direction: curlDirection[pageIndex],
                gutter: gutter,
                curlFromLeft: pageIndex == 0 ? 1 : 0
            )

            encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentTexture(pageBackTextures[pageIndex] ?? blankBackTexture, index: 1)
            encoder.drawIndexedPrimitives(
                type: .triangle,
                indexCount: indexCount,
                indexType: .uint16,
                indexBuffer: indexBuffer,
                indexBufferOffset: 0
            )
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        setNeedsDisplay()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard bounds.width > gutterWidth else { return false }
        let touchX = touch.location(in: self).x
        guard abs(touchX - bounds.midX) > gutterWidth / 2 else {
            activePage = nil
            return false
        }
        activePage = touchX < bounds.midX ? 0 : 1
        return true
    }

    private func animateCurl(page: Int, to target: Float, completesTurn: Bool, turnDirection: Bool) {
        animationDisplayLink?.invalidate()
        animationPage = page
        animationStartTime = CACurrentMediaTime()
        animationStartProgress = curlProgress[page]
        animationTargetProgress = target
        animationCompletesTurn = completesTurn
        animationTurnDirection = turnDirection

        let displayLink = CADisplayLink(target: self, selector: #selector(updateCurlAnimation))
        animationDisplayLink = displayLink
        displayLink.add(to: .main, forMode: .common)
    }

    @objc private func updateCurlAnimation() {
        guard let page = animationPage else {
            animationDisplayLink?.invalidate()
            animationDisplayLink = nil
            return
        }

        let duration: CFTimeInterval = animationCompletesTurn ? 0.22 : 0.18
        let elapsed = CACurrentMediaTime() - animationStartTime
        let t = min(max(Float(elapsed / duration), 0), 1)
        let eased = 1 - pow(1 - t, 3)
        curlProgress[page] = animationStartProgress
            + (animationTargetProgress - animationStartProgress) * eased
        setNeedsDisplay()

        guard t >= 1 else { return }
        animationDisplayLink?.invalidate()
        animationDisplayLink = nil
        animationPage = nil

        if animationCompletesTurn {
            onPageTurn?(page, animationTurnDirection)
        }
        curlProgress[page] = 0
        setNeedsDisplay()
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let page = activePage, bounds.width > 0 else { return }
        let pageWidth = max(bounds.width / 2, 1)
        switch gesture.state {
        case .began:
            dragStartProgress = curlProgress[page]
        case .changed:
            let translation = Float(gesture.translation(in: self).x / pageWidth)
            curlProgress[page] = min(max(dragStartProgress + abs(translation), 0), 1)
            curlDirection[page] = translation >= 0 ? 1 : -1
            setNeedsDisplay()
        case .ended, .cancelled, .failed:
            let translation = gesture.translation(in: self).x
            let completed = gesture.state == .ended && curlProgress[page] > 0.42
            activePage = nil
            animateCurl(
                page: page,
                to: completed ? 1 : 0,
                completesTurn: completed,
                turnDirection: translation > 0
            )
        default:
            break
        }
    }
}
