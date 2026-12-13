//
//  CenterSpineRendererView.swift
//  Aidoku
//
//  Experimental two-leaf page-curl overlay used by the double-page reader.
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
    private weak var gestureHostView: UIView?
    private var pagePanGesture: UIPanGestureRecognizer?

    var canBeginPageTurn: (() -> Bool)?
    var onCurlStateChanged: ((Bool) -> Void)?

    var hasPages: Bool { pageTextures.allSatisfy { $0 != nil } }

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
        buildIndexBuffer(device: device)
        buildPipeline(device: device)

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

    /// Installs the horizontal curl gesture on the existing zoom container.
    /// The Metal view itself stays non-interactive so the underlying page views
    /// continue receiving OCR, dictionary, and accessibility interactions.
    func attachPanGesture(to hostView: UIView) {
        if let pagePanGesture {
            gestureHostView?.removeGestureRecognizer(pagePanGesture)
        }
        gestureHostView = hostView
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        hostView.addGestureRecognizer(pan)
        pagePanGesture = pan
    }

    func resetCurl() {
        animationDisplayLink?.invalidate()
        animationDisplayLink = nil
        animationPage = nil
        activePage = nil
        curlProgress = [0, 0]
        onCurlStateChanged?(false)
        setNeedsDisplay()
    }

    func clearPages() {
        pageTextures = [nil, nil]
        resetCurl()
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
            clearPages()
            return
        }
        pageTextures[0] = try? loader.newTexture(cgImage: leftCGImage, options: options)
        pageTextures[1] = try? loader.newTexture(cgImage: rightCGImage, options: options)
        setNeedsDisplay()
    }

    func setPageTextures(left: MTLTexture?, right: MTLTexture?) {
        animationDisplayLink?.invalidate()
        animationDisplayLink = nil
        pageTextures = [left, right]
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

    private func pageFrame(for pageIndex: Int) -> CGRect? {
        guard
            pageTextures.indices.contains(pageIndex),
            let texture = pageTextures[pageIndex],
            bounds.width > gutterWidth,
            bounds.height > 0
        else { return nil }

        let leafWidth = (bounds.width - gutterWidth) / 2
        let leafAspect = leafWidth / bounds.height
        let imageAspect = CGFloat(texture.width) / CGFloat(max(texture.height, 1))
        let widthScale = min(1, imageAspect / max(leafAspect, 0.001))
        let heightScale = min(1, leafAspect / max(imageAspect, 0.001))
        let pageWidth = leafWidth * widthScale
        let pageHeight = bounds.height * heightScale
        let leafCenter = pageIndex == 0
            ? (bounds.minX + bounds.midX - gutterWidth / 2) / 2
            : (bounds.midX + gutterWidth / 2 + bounds.maxX) / 2
        let x = leafCenter - pageWidth / 2
        return CGRect(
            x: x,
            y: bounds.midY - pageHeight / 2,
            width: pageWidth,
            height: pageHeight
        )
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard bounds.width > gutterWidth, hasPages else { return false }
        let location = touch.location(in: self)
        guard abs(location.x - bounds.midX) > gutterWidth / 2 else {
            activePage = nil
            return false
        }
        let pageIndex = location.x < bounds.midX ? 0 : 1
        guard pageFrame(for: pageIndex)?.contains(location) == true else {
            activePage = nil
            return false
        }
        activePage = pageIndex
        return true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard canBeginPageTurn?() ?? true,
              let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y) * 1.15
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // The host scroll view is disabled while a spread is displayed; allow
        // its pan recognizer to coexist without stealing taps from page content.
        if let scrollView = gestureRecognizer.view?.superview as? UIScrollView,
           otherGestureRecognizer === scrollView.panGestureRecognizer {
            return true
        }
        return false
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
        onCurlStateChanged?(false)
        setNeedsDisplay()
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let page = activePage, bounds.width > 0 else { return }
        let pageWidth = max(bounds.width / 2, 1)
        switch gesture.state {
        case .began:
            dragStartProgress = curlProgress[page]
            onCurlStateChanged?(true)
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
