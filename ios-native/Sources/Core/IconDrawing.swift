import Foundation

/// Рисунок значка на сетке 24 × 24. Экраны называют значки именами системных символов, рисунок выбирается здесь:
/// набор Meteor Icons — общий с сайтом (`IconCatalog`). Имени нет в списке — `LineIcon` покажет системный символ.
struct IconDrawing {
    enum Kind: Character {
        case line = "l", fill = "f", cut = "c", wideCut = "w"
    }

    enum Step: Equatable {
        case move(CGPoint), line(CGPoint), curve(CGPoint, CGPoint, CGPoint), close
    }

    struct Part {
        let kind: Kind
        let steps: [Step]
    }

    let parts: [Part]
    /// Во сколько раз сетка больше размера, названного в экране.
    let scale: CGFloat
    /// Знак (стрелка, крестик, галочка), а не картинка: поле по самому рисунку, как у системного символа.
    let isSign: Bool

    init?(symbol: String) {
        guard let name = Self.names[symbol], let source = IconCatalog.drawings[name],
              let parts = Self.parts(source) else { return nil }
        self.parts = parts
        scale = Self.signs[name] ?? 1.11
        isSign = Self.signs[name] != nil
    }

    static func parts(_ source: String) -> [Part]? {
        var parts: [Part] = []
        for piece in source.split(separator: "|") {
            guard let letter = piece.first, let kind = Kind(rawValue: letter),
                  let steps = steps(piece.dropFirst()) else { return nil }
            parts.append(Part(kind: kind, steps: steps))
        }
        return parts.isEmpty ? nil : parts
    }

    private static func steps(_ path: Substring) -> [Step]? {
        var steps: [Step] = []
        var rest = path
        while let command = rest.first {
            rest = rest.dropFirst()
            let end = rest.firstIndex { $0.isLetter } ?? rest.endIndex
            let values = rest[..<end].split(separator: " ").compactMap { Double($0) }
            rest = rest[end...]
            func point(_ index: Int) -> CGPoint { CGPoint(x: values[index], y: values[index + 1]) }
            switch (command, values.count) {
            case ("M", 2): steps.append(.move(point(0)))
            case ("L", 2): steps.append(.line(point(0)))
            case ("C", 6): steps.append(.curve(point(0), point(2), point(4)))
            case ("Z", 0): steps.append(.close)
            default: return nil
            }
        }
        return steps.isEmpty ? nil : steps
    }

    /// Знаки занимают малую часть сетки — их сетка крупнее, чтобы видимый размер остался как у системных
    /// (замер снимков 0.22.1).
    private static let signs: [String: CGFloat] = [
        "arrowDown": 1.25, "arrowRight": 1.25, "arrowUp": 1.25, "arrowUpRight": 1.4, "check": 1.25,
        "chevronDown": 1.5, "chevronLeft": 1.5, "chevronRight": 1.5, "chevronUp": 1.5, "chevronsUpDown": 1.45,
        "discCheck": 1.07, "discFilter": 1.07, "discMinus": 1.07, "discPlus": 1.07, "discXmark": 1.07,
        "info": 1.35, "minus": 1.24, "more": 1.25, "plus": 1.24, "stop": 1.45, "xmark": 1.35,
    ]

    /// Системное имя → рисунок. Проверка, что имена экранов здесь есть: `node tools/ios_icons.cjs --check`.
    static let names: [String: String] = [
        "arrow.clockwise": "refresh",
        "arrow.counterclockwise": "rotateLeft",
        "arrow.down": "arrowDown",
        "arrow.down.right.and.arrow.up.left": "compress",
        "arrow.down.to.line": "arrowDownToLine",
        "arrow.left.and.right": "arrowsHorizontal",
        "arrow.left.arrow.right": "arrowsLeftRight",
        "arrow.right": "arrowRight",
        "arrow.triangle.branch": "gitBranch",
        "arrow.turn.down.right": "turnDownRight",
        "arrow.up": "arrowUp",
        "arrow.up.arrow.down": "arrowsUpDown",
        "arrow.up.left.and.arrow.down.right": "enlarge",
        "arrow.up.right": "arrowUpRight",
        "arrow.uturn.backward": "undo",
        "bolt": "bolt",
        "book": "bookOpen",
        "book.closed": "bookOpen",
        "books.vertical": "books",
        "brain": "brain",
        "bubble.left": "comment",
        "bubble.left.and.bubble.right": "chats",
        "bubble.left.and.bubble.right.fill": "chatsFill",
        "bubble.left.and.text.bubble.right": "commentText",
        "camera": "camera",
        "character.bubble": "language",
        "chart.bar": "bars3",
        "checklist": "listChecks",
        "checkmark": "check",
        "checkmark.circle": "circleCheck",
        "checkmark.circle.fill": "discCheck",
        "chevron.down": "chevronDown",
        "chevron.left": "chevronLeft",
        "chevron.left.forwardslash.chevron.right": "fileCode",
        "chevron.right": "chevronRight",
        "chevron.up": "chevronUp",
        "chevron.up.chevron.down": "chevronsUpDown",
        "circle": "ring",
        "circle.dotted": "pending",
        "circle.lefthalf.filled": "half",
        "clock": "clock",
        "clock.arrow.circlepath": "clockRotate",
        "cpu": "microchip",
        "cursorarrow": "pointer",
        "desktopcomputer": "desktop",
        "display": "desktop",
        "doc.badge.plus": "filePlus",
        "doc.on.doc": "copy",
        "doc.richtext": "document",
        "doc.text": "fileText",
        "dollarsign.circle": "circleDollar",
        "ellipsis": "more",
        "eraser": "eraser",
        "exclamationmark.circle": "circleExclamation",
        "exclamationmark.triangle": "triangleExclamation",
        "externaldrive": "database",
        "eye": "eye",
        "eye.slash": "eyeOff",
        "film": "videoFrame",
        "folder": "folder",
        "folder.badge.gearshape": "folderOpen",
        "folder.badge.minus": "folderMinus",
        "folder.badge.plus": "folderPlus",
        "gauge.with.dots.needle.67percent": "gauge",
        "globe": "globe",
        "info": "info",
        "info.circle": "circleInfo",
        "iphone": "phone",
        "iphone.radiowaves.left.and.right": "haptic",
        "key": "key",
        "keyboard": "keyboard",
        "lightbulb": "lightbulb",
        "line.3.horizontal": "menuLines",
        "line.3.horizontal.decrease": "filter",
        "line.3.horizontal.decrease.circle": "filter",
        "line.3.horizontal.decrease.circle.fill": "discFilter",
        "lock": "lock",
        "lock.fill": "lockFill",
        "lock.open": "unlock",
        "macwindow": "browser",
        "magnifyingglass": "search",
        "memorychip": "microchip",
        "message": "comment",
        "mic": "microphone",
        "minus": "minus",
        "minus.circle.fill": "discMinus",
        "pencil": "pencil",
        "person": "user",
        "person.2": "users",
        "photo": "image",
        "photo.badge.plus": "imagePlus",
        "photo.on.rectangle": "images",
        "photo.on.rectangle.angled": "artStack",
        "photo.on.rectangle.angled.fill": "artStackFill",
        "rectangle.on.rectangle.angled": "presetCards",
        "rectangle.on.rectangle.angled.fill": "presetCardsFill",
        "snowflake": "snowflake",
        "snowflake.slash": "snowOff",
        "pin": "pin",
        "pin.fill": "pinFill",
        "pin.slash": "pinOff",
        "play": "play",
        "play.fill": "playFill",
        "plus": "plus",
        "plus.circle": "circlePlus",
        "plus.circle.fill": "discPlus",
        "plus.square.on.square": "copy",
        "power": "power",
        "questionmark.bubble": "commentQuestion",
        "rectangle.3.group": "panelsTop",
        "rectangle.on.rectangle": "panelsTop",
        "rectangle.portrait.and.arrow.right": "logOut",
        "rectangle.split.2x1": "split",
        "repeat": "repeat",
        "selection.pin.in.out": "textCursor",
        "slider.horizontal.3": "sliders",
        "sparkles": "sparkles",
        "speaker.wave.2": "volume",
        "square.and.arrow.down": "download",
        "square.and.arrow.up": "upload",
        "square.and.pencil": "compose",
        "star": "star",
        "star.fill": "starFill",
        "star.slash": "starOff",
        "stop.fill": "stop",
        "tablecells": "table",
        "terminal": "agentTab",
        "terminal.fill": "agentTabFill",
        "text.badge.plus": "queue",
        "text.bubble": "commentText",
        "textformat": "text",
        "trash": "trash",
        "waveform": "waveLines",
        "wifi.slash": "wifiOff",
        "wrench": "wrench",
        "xmark": "xmark",
        "xmark.circle.fill": "discXmark",
    ]
}
