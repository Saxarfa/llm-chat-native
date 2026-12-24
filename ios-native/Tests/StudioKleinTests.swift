import XCTest
@testable import LLMChat

/// FLUX 3 Klein: теги, референсы и рамки (`StudioKleinReferences.tsx`, `StudioBoundingBoxes.tsx`).
final class StudioKleinTests: XCTestCase {
    private let model = "flux3-image-klein-int8-convrot.safetensors"
    private let reach = CGSize(width: 0.06, height: 0.06)

    private func art(_ id: String) -> StudioJob {
        var job = StudioJob(id: id)
        job.status = "done"
        job.images = 1
        job.width = 832
        job.height = 1216
        return job
    }

    func testTags() {
        XCTAssertTrue(StudioKlein.hasTags("кот как на <ref_image_0>"))
        XCTAssertTrue(StudioKlein.hasTags("<obj_12> сидит"))
        XCTAssertFalse(StudioKlein.hasTags("<obj_> <ref_image_x> obj_1"))
        XCTAssertEqual(StudioKlein.referenceTag(0), "<ref_image_0>")
        XCTAssertEqual(StudioKlein.boxTag(0), "<obj_1>")
        var draft = StudioDraft()
        draft.insert(tag: "<obj_1>")
        XCTAssertEqual(draft.prompt, "<obj_1>")
        draft.prompt = "  кот \n"
        draft.insert(tag: "<ref_image_0>")
        XCTAssertEqual(draft.prompt, "  кот <ref_image_0>")
        draft.prompt = String(repeating: "a", count: 15_999)
        draft.insert(tag: "<obj_1>")
        XCTAssertEqual(draft.prompt.count, 15_999, "тег, не влезающий в предел, промпт не режет")
    }

    func testArtReferenceAndReferenceSize() {
        let reference = StudioReference(art: art("abc"))
        XCTAssertEqual(reference.json["id"] as? String, "job:abc")
        XCTAssertEqual(reference.json["job_id"] as? String, "abc")
        XCTAssertEqual(reference.json["source"] as? String, "job")
        XCTAssertEqual(reference.json["width"] as? Int, 832)
        var draft = StudioDraft()
        draft.model = model
        draft.size = "ref"
        draft.setReferences((0..<12).map { StudioReference(art: art("a\($0)")) })
        XCTAssertEqual(draft.references.count, 10)
        XCTAssertEqual(draft.size, "ref")
        draft.setReferences([])
        XCTAssertEqual(draft.size, "1024x1024", "без референсов размера «По референсу» нет")
        // У другого движка этого размера нет даже при оставшихся референсах.
        draft.model = "anima_baseV10.safetensors"
        draft.size = "ref"
        draft.references = [StudioReference(art: art("a"))]
        XCTAssertEqual(draft.problem(models: nil), "Размеры должны быть от 256 до 4096 px и кратны 8.")
    }

    func testDrawBox() {
        var drag = StudioBoxDrag(at: CGPoint(x: 0.8, y: 0.9), boxes: [], selected: nil, reach: reach)
        XCTAssertEqual(drag.mode, .draw)
        drag.move(to: CGPoint(x: 0.2, y: 1.4))
        let box = drag.finished.boxes.first
        XCTAssertEqual(drag.finished.selected, 0)
        XCTAssertEqual(box?.x, 0.2)
        XCTAssertEqual(box?.y, 0.9)
        XCTAssertEqual(box?.w, 0.6)
        XCTAssertEqual(box?.h, 0.1, "палец за краем поля — рамка до края")
        XCTAssertEqual(box?.type, "obj")
        // Случайное касание рамки не создаёт и снимает выбор.
        drag = StudioBoxDrag(at: CGPoint(x: 0.5, y: 0.5), boxes: [], selected: nil, reach: reach)
        drag.move(to: CGPoint(x: 0.52, y: 0.7))
        XCTAssertTrue(drag.finished.boxes.isEmpty)
        XCTAssertNil(drag.finished.selected)
    }

    func testBoxLimit() {
        let boxes = (0..<20).map { _ in StudioBox(x: 0, y: 0, w: 0.1, h: 0.1) }
        var drag = StudioBoxDrag(at: CGPoint(x: 0.5, y: 0.5), boxes: boxes, selected: 0, reach: reach)
        XCTAssertEqual(drag.mode, .idle)
        drag.move(to: CGPoint(x: 0.9, y: 0.9))
        XCTAssertEqual(drag.finished.boxes, boxes)
        XCTAssertNil(drag.sketch)
        XCTAssertNil(drag.finished.selected)
    }

    func testMoveBoxStaysInside() {
        var first = StudioBox(x: 0.1, y: 0.1, w: 0.3, h: 0.3)
        first.desc = "кот"
        let boxes = [first, StudioBox(x: 0.2, y: 0.2, w: 0.3, h: 0.3)]
        // Под пальцем две рамки: берётся выбранная, без выбора — верхняя.
        XCTAssertEqual(StudioBoxDrag(at: CGPoint(x: 0.3, y: 0.3), boxes: boxes, selected: 0, reach: reach).mode, .move(0))
        XCTAssertEqual(StudioBoxDrag(at: CGPoint(x: 0.3, y: 0.3), boxes: boxes, selected: nil, reach: reach).mode, .move(1))
        var drag = StudioBoxDrag(at: CGPoint(x: 0.2, y: 0.2), boxes: boxes, selected: 0, reach: reach)
        XCTAssertEqual(drag.finished.boxes, boxes, "нажатие без движения рамку не меняет")
        drag.move(to: CGPoint(x: 1, y: 0.25))
        XCTAssertEqual(drag.moved[0].x, 0.7)
        XCTAssertEqual(drag.moved[0].y, 0.15)
        XCTAssertEqual(drag.moved[0].w, 0.3)
        XCTAssertEqual(drag.moved[0].desc, "кот")
        XCTAssertEqual(drag.moved[1], boxes[1])
        drag.move(to: .zero)
        XCTAssertEqual(drag.moved[0].x, 0)
        XCTAssertEqual(drag.finished.selected, 0)
    }

    func testResizeBox() {
        let boxes = [StudioBox(x: 0.2, y: 0.2, w: 0.4, h: 0.4)]
        var drag = StudioBoxDrag(at: CGPoint(x: 0.61, y: 0.59), boxes: boxes, selected: 0, reach: reach)
        XCTAssertEqual(drag.mode, .resize(0, .bottomRight))
        drag.move(to: CGPoint(x: 1.2, y: 0.1))
        XCTAssertEqual(drag.moved[0].x, 0.2)
        XCTAssertEqual(drag.moved[0].w, 0.8)
        XCTAssertEqual(drag.moved[0].h, 0.03, "не меньше допустимого")
        drag = StudioBoxDrag(at: CGPoint(x: 0.2, y: 0.2), boxes: boxes, selected: 0, reach: reach)
        drag.move(to: CGPoint(x: 0.9, y: 0.05))
        XCTAssertEqual(drag.moved[0].x, 0.57)
        XCTAssertEqual(drag.moved[0].y, 0.05)
        XCTAssertEqual(drag.moved[0].h, 0.55)
        // Углы работают только у выбранной рамки.
        XCTAssertEqual(StudioBoxDrag(at: CGPoint(x: 0.61, y: 0.61), boxes: boxes, selected: nil, reach: reach).mode, .draw)
    }

    /// Любая итоговая рамка подходит серверу: x и y меньше 1, стороны больше 0, край не дальше 1.
    func testBoxesAlwaysFitServer() {
        let steps = stride(from: -0.1, through: 1.1, by: 0.171).map { $0 }
        for x in steps { for y in steps { for toX in steps { for toY in steps {
            for selected in [nil, 0] as [Int?] {
                var drag = StudioBoxDrag(at: CGPoint(x: x, y: y), boxes: [StudioBox(x: 0.3333, y: 0.1, w: 0.6667, h: 0.03)],
                                         selected: selected, reach: reach)
                drag.move(to: CGPoint(x: toX, y: toY))
                for box in drag.finished.boxes
                where !(box.x >= 0 && box.x < 1 && box.y >= 0 && box.y < 1 && box.w > 0 && box.h > 0
                    && box.x + box.w <= 1 + 1e-6 && box.y + box.h <= 1 + 1e-6) {
                    return XCTFail("рамка вне кадра: \(box)")
                }
            }
        } } } }
    }

    /// Предел длины — в UTF-16, как у полей сайта; эмодзи не режется.
    func testClip() {
        XCTAssertEqual(StudioText.clip("абв", 3), "абв")
        XCTAssertEqual(StudioText.clip("абвг", 3), "абв")
        XCTAssertEqual(StudioText.clip("аб👨‍👩‍👧", 5), "аб")
    }

    @MainActor
    func testReferencesInStudio() {
        let studio = StudioModel()
        defer { studio.reset() }
        studio.ready = true
        studio.draft.model = model
        studio.addReference(art("a"))
        studio.addReference(art("a"))
        XCTAssertEqual(studio.draft.references.count, 1)
        XCTAssertEqual(studio.flash, "Уже в референсах")
        studio.addReference(art("b"))
        studio.moveReference(from: 1, to: 0)
        XCTAssertEqual(studio.draft.references.map(\.jobID), ["b", "a"])
        studio.removeReference(at: 0)
        XCTAssertEqual(studio.draft.references.map(\.jobID), ["a"])
        for index in 0..<12 { studio.addReference(art("n\(index)")) }
        XCTAssertEqual(studio.draft.references.count, 10)
        XCTAssertEqual(studio.flash, "Максимум референсов: 10")
        // Пока идёт цикл, настройки арта не меняются.
        studio.loop = true
        studio.removeReference(at: 0)
        studio.setBoxes([StudioBox(x: 0, y: 0, w: 0.5, h: 0.5)])
        XCTAssertEqual(studio.draft.references.count, 10)
        XCTAssertTrue(studio.draft.boxes.isEmpty)
        studio.loop = false
        studio.draft.model = "anima_baseV10.safetensors"
        studio.setBoxes([StudioBox(x: 0, y: 0, w: 0.5, h: 0.5)])
        XCTAssertTrue(studio.draft.boxes.isEmpty)
    }

    @MainActor
    func testUpsamplerAvailability() {
        let studio = StudioModel()
        defer { studio.reset() }
        studio.ready = true
        studio.draft.model = model
        studio.draft.upsample = true
        XCTAssertEqual(studio.upsamplerBlock, "Апсэмплер Qwen3.5-9B не установлен в ComfyUI")
        XCTAssertFalse(studio.upsamplerOn)
        studio.config = StudioConfig(json: ["online": true, "flux3_upsampler": true])
        XCTAssertTrue(studio.upsamplerOn)
        studio.draft.prompt = "<obj_1> кот"
        XCTAssertFalse(studio.upsamplerOn)
        studio.toggleUpsampler()
        XCTAssertTrue(studio.draft.upsample)
        studio.draft.prompt = "кот"
        studio.toggleUpsampler()
        XCTAssertFalse(studio.draft.upsample)
    }
}
