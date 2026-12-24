import CoreImage
import CoreML
import Vision

/// Кадр → лицо → выравнивание → отпечаток. Всё на этом Mac: Vision ищет лицо, модель SFace считает отпечаток.
/// Зовётся только с очереди камеры, по одному кадру.
nonisolated final class FaceEngine: @unchecked Sendable {
    private let model: MLModel
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private let face: CVPixelBuffer

    enum Failure: Error { case noModel }

    convenience init() throws {
        guard let url = Bundle.main.url(forResource: "SFace", withExtension: "mlmodelc") else { throw Failure.noModel }
        try self.init(compiled: url)
    }

    init(compiled url: URL) throws {
        let c = MLModelConfiguration()
        c.computeUnits = .all
        model = try MLModel(contentsOf: url, configuration: c)
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, FaceAlign.side, FaceAlign.side, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &b)
        guard let b else { throw Failure.noModel }
        face = b
    }

    func analyze(_ px: CVPixelBuffer) throws -> FaceFrame {
        let handler = VNImageRequestHandler(cvPixelBuffer: px)
        let find = VNDetectFaceRectanglesRequest()
        try handler.perform([find])
        var out = FaceFrame()
        guard let all = find.results, let main = all.max(by: { $0.boundingBox.height < $1.boundingBox.height }) else { return out }
        // Мелкие лица на фоне (постер, прохожий вдалеке) не считаем.
        out.faces = all.filter { $0.boundingBox.height > main.boundingBox.height * 0.4 }.count
        let deg = 180 / Double.pi
        out.yaw = (main.yaw?.doubleValue ?? 0) * deg
        out.pitch = (main.pitch?.doubleValue ?? 0) * deg
        out.roll = (main.roll?.doubleValue ?? 0) * deg
        out.size = main.boundingBox.height

        let marks = VNDetectFaceLandmarksRequest(), quality = VNDetectFaceCaptureQualityRequest()
        marks.inputFaceObservations = [main]
        quality.inputFaceObservations = [main]
        try handler.perform([marks, quality])
        out.quality = quality.results?.first?.faceCaptureQuality ?? 0
        let size = CGSize(width: CVPixelBufferGetWidth(px), height: CVPixelBufferGetHeight(px))
        guard let l = marks.results?.first?.landmarks, let points = Self.points(l, size),
              let t = FaceAlign.transform(from: points) else { return out }
        out.print = try embed(CIImage(cvPixelBuffer: px).transformed(by: t))
        return out
    }

    /// Отпечаток уже выровненного лица 112×112.
    func embed(_ image: CIImage) throws -> FacePrint? {
        context.render(image, to: face, bounds: CGRect(x: 0, y: 0, width: FaceAlign.side, height: FaceAlign.side), colorSpace: nil)
        let r = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["face": MLFeatureValue(pixelBuffer: face)]))
        guard let a = r.featureValue(for: "embedding")?.multiArrayValue else { return nil }
        return FacePrint((0 ..< a.count).map { a[$0].floatValue })
    }

    /// Пять точек лица в координатах снимка. «Левое» и «правое» — как на снимке, а не как у человека.
    private static func points(_ l: VNFaceLandmarks2D, _ size: CGSize) -> [CGPoint]? {
        func center(_ r: VNFaceLandmarkRegion2D?) -> CGPoint? {
            guard let p = r?.pointsInImage(imageSize: size), !p.isEmpty else { return nil }
            return CGPoint(x: p.reduce(0) { $0 + $1.x } / CGFloat(p.count), y: p.reduce(0) { $0 + $1.y } / CGFloat(p.count))
        }
        guard let a = center(l.leftEye), let b = center(l.rightEye),
              let lips = l.outerLips?.pointsInImage(imageSize: size), lips.count > 2 else { return nil }
        let (left, right) = a.x <= b.x ? (a, b) : (b, a)
        // Вдоль линии глаз: при наклоне головы самый левый пиксель рта — не всегда его угол.
        let axis = CGPoint(x: right.x - left.x, y: right.y - left.y)
        func along(_ p: CGPoint) -> CGFloat { p.x * axis.x + p.y * axis.y }
        func down(_ p: CGPoint) -> CGFloat { (p.x - left.x) * axis.y - (p.y - left.y) * axis.x }
        guard let mouthL = lips.min(by: { along($0) < along($1) }), let mouthR = lips.max(by: { along($0) < along($1) }),
              // Кончик носа — нижняя точка его спинки.
              let nose = l.noseCrest?.pointsInImage(imageSize: size).max(by: { down($0) < down($1) }) ?? center(l.nose) else { return nil }
        return [left, right, nose, mouthL, mouthR]
    }
}
