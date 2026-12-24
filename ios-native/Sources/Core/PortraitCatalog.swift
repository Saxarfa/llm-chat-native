// Генерируется командой node tools/ios_portraits.cjs из modelAvatar.ts и PixelPortrait.tsx.
enum PortraitCatalog {
    static let automaticCharacters = ["cat","bot","bunny","frog","ghost","sprout"]
    static let automaticColors = ["#63d8ae","#77bbff","#b59aff","#f694bb","#ffba63","#b2d966"]
    static let palette = ["#63d8ae","#77bbff","#b59aff","#f694bb","#ffba63","#b2d966","#47e3e8","#5964db","#913eb3","#e44160","#ffe56e","#f1f4ff"]
    static let characters = [
        Choice("cat", "Кот"),
        Choice("bot", "Робот"),
        Choice("bunny", "Заяц"),
        Choice("frog", "Лягушка"),
        Choice("ghost", "Призрак"),
        Choice("sprout", "Росток"),
        Choice("fox", "Лиса"),
        Choice("bear", "Медведь"),
        Choice("panda", "Панда"),
        Choice("owl", "Сова"),
        Choice("axolotl", "Аксолотль"),
        Choice("bee", "Пчела"),
        Choice("dragon", "Дракон"),
        Choice("bat", "Летучая мышь"),
        Choice("octopus", "Осьминог"),
        Choice("slime", "Слайм"),
        Choice("mushroom", "Гриб"),
        Choice("flame", "Огонёк"),
        Choice("wizard", "Маг"),
        Choice("astronaut", "Космонавт"),
        Choice("alien", "Пришелец"),
        Choice("ninja", "Ниндзя"),
        Choice("king", "Король"),
        Choice("dj", "Диджей"),
    ]
    static let expressions = [
        Choice("smile", "Улыбка"),
        Choice("focus", "Сосредоточенность"),
        Choice("alarm", "Удивление"),
        Choice("sleepy", "Сон"),
        Choice("wink", "Подмигивание"),
        Choice("joy", "Радость"),
        Choice("love", "Влюблённость"),
        Choice("cool", "В очках"),
        Choice("stars", "Восторг"),
        Choice("tongue", "Дразнится"),
        Choice("laugh", "Хохот"),
        Choice("smirk", "Ухмылка"),
        Choice("sad", "Грусть"),
        Choice("cry", "Слёзы"),
        Choice("angry", "Злость"),
        Choice("dizzy", "Головокружение"),
        Choice("flat", "Безразличие"),
        Choice("nervous", "Волнение"),
    ]
    struct Layer {
        let path: String
        let paint: String

        init(_ path: String, _ paint: String) {
            self.path = path
            self.paint = paint
        }
    }
    static let bodies: [String: [Layer]] = [
        "cat": [
            Layer("M2 2h2v1h1v1h1v1h4V4h1V3h1V2h2v10h-1v1h-2v1H5v-1H3v-1H2z", "body"),
            Layer("M3 4h1v1h1v1H3zM13 4h-1v1h-1v1h2zM7 5h2v1H7z", "light"),
        ],
        "bot": [
            Layer("M7 1h2v2H8v1h4v1h2v3h1v3h-1v2h-2v1H4v-1H2v-2H1V8h1V5h2V4h3z", "body"),
            Layer("M7 1h2v2H7zM4 5h8v1H4zM1 8h1v3H1zM14 8h1v3h-1z", "light"),
        ],
        "bunny": [
            Layer("M3 1h2v1h1v4h4V2h1V1h2v5h-1v1h1v1h1v4h-1v1h-2v1H5v-1H3v-1H2V8h1V7h1V6H3z", "body"),
            Layer("M4 2h1v4H4zM11 2h1v4h-1z", "light"),
        ],
        "frog": [
            Layer("M3 3h3v1h1v2h2V4h1V3h3v1h1v4h1v4h-1v1h-2v1H4v-1H2v-1H1V8h1V4h1z", "body"),
            Layer("M3 4h3v2H3zM10 4h3v2h-3zM5 12h6v1H5z", "light"),
        ],
        "ghost": [
            Layer("M6 2h4v1h2v1h1v2h1v8h-2v-1h-2v2H8v-1H6v-1H4v1H2V6h1V4h1V3h2z", "body"),
            Layer("M5 4h2v1H5zM4 5h1v2H4zM8 3h2v1H8z", "light"),
        ],
        "sprout": [
            Layer("M4 1h2v1h2v2h1V2h3V1h2v2h-1v1h-3v1H9v1h3v1h1v1h1v4h-1v1h-2v1H5v-1H3v-1H2V8h1V7h1V6h3V4H5V3H4z", "body"),
            Layer("M5 2h2v1H5zM10 2h3v1h-3zM5 6h3v1H5z", "light"),
        ],
        "fox": [
            Layer("M1 1h2v1h2v2h6V2h2V1h2v5h-1v3h1v2h-2v1h-2v1h-1v1H9v1H7v-1H6v-1H5v-1H3v-1H1V9h1V6H1z", "body"),
            Layer("M1 9h2v1h2v1h1v2H5v-1H3v-1H1zM15 9h-2v1h-2v1h-1v2h1v-1h2v-1h2z", "light"),
            Layer("M2 3h1v1h1v2H2zM14 3h-1v1h-1v2h2zM7 13h2v1H7z", "shade"),
        ],
        "bear": [
            Layer("M2 2h3v1h1v1h4V3h1V2h3v1h1v3h-2v1h1v5h-1v1h-2v1H5v-1H3v-1H2V7h1V6H1V3h1z", "body"),
            Layer("M2 3h2v2H2zM12 3h2v2h-2zM5 10h1V9h4v1h1v2h-1v1H6v-1H5z", "light"),
        ],
        "panda": [
            Layer("M2 2h3v1h1v1h4V3h1V2h3v1h1v3h-1v1h1v5h-2v1h-2v1H5v-1H3v-1H1V7h1V6H1V3h1z", "body"),
            Layer("M5 4h6v1h2v1H9v1H7V6H3V5h2zM2 11h3v1h1v1H5v-1H3v-1zM14 11h-3v1h-1v1h1v-1h2v-1z", "light"),
            Layer("M2 2h3v1h1v1H4v1H3v1H1V3h1zM14 2h-3v1h-1v1h2v1h1v1h2V3h-1zM3 6h3v1H3v3H2V7h1zM13 6h-3v1h3v3h1V7h-1z", "shade"),
        ],
        "owl": [
            Layer("M2 2h1v1h2v1h6V3h2V2h1v7h1v4h-2v-1h-1v2H4v-2H3v1H1V9h1z", "body"),
            Layer("M3 6h3v1h1v3H6v1H3v-1H2V7h1zM13 6h-3v1H9v3h1v1h3v-1h1V7h-1z", "light"),
            Layer("M7 9h2v1H7zM4 13h3v2H4zM9 13h3v2H9z", "#ffbb44"),
        ],
        "axolotl": [
            Layer("M5 4h6v1h2v1h1v6h-1v1h-2v1H5v-1H3v-1H2V6h1V5h2z", "body"),
            Layer("M5 5h3v1H5zM4 6h1v1H4z", "light"),
            Layer("M1 2h2v2h1v2H2V5H1zM15 2h-2v2h-1v2h2V5h1zM0 7h3v2H0zM13 7h3v2h-3zM1 10h2v2H2v1H0v-2h1zM15 10h-2v2h1v1h2v-2h-1z", "#ff618d"),
        ],
        "bee": [
            Layer("M6 3h4v1h2v1h1v2h1v5h-2v1h-2v1H6v-1H4v-1H2V7h1V5h1V4h2z", "body"),
            Layer("M1 4h2v1h1v2H3v2H1V8H0V5h1zM15 4h-2v1h-1v2h1v2h2V8h1V5h-1z", "light"),
            Layer("M4 5h8v1H4zM4 12h8v1H4z", "shade"),
            Layer("M3 1h2v1h1v2H5V3H3zM13 1h-2v1h-1v2h1V3h2z", "#ffcc4d"),
        ],
        "dragon": [
            Layer("M1 4h2v1h2V4h1V3h1V1h2v2h1v1h1v1h2V4h2v3h-1v3h1v2h-2v1h-2v1H5v-1H3v-1H1v-2h1V7H1z", "body"),
            Layer("M7 3h2v2H7zM2 10h1v1H2zM13 10h1v1h-1zM5 12h1v2H5zM10 12h1v2h-1z", "light"),
            Layer("M2 1h2v2h1v2H3V4H2zM14 1h-2v2h-1v2h2V4h1z", "#ffcf7c"),
        ],
        "bat": [
            Layer("M0 2h2v2h2v2h1V4h6v2h1V4h2V2h2v9h-1v-1h-1v2h-2v1h-2v1H6v-1H4v-1H2v-2H1v1H0z", "body"),
            Layer("M1 5h1v1h1v3H2V8H1zM15 5h-1v1h-1v3h1V8h1zM5 11h1v2H5zM10 11h1v2h-1z", "light"),
            Layer("M6 4h4v1H6zM7 5h2v1H7z", "shade"),
        ],
        "octopus": [
            Layer("M6 2h4v1h2v1h1v2h1v5h1v-1h1v3h-1v1h-2v-1h-1v2h-2v-2H9v1H7v-1H6v2H4v-2H3v1H1v-1H0v-3h1v1h1V6h1V4h1V3h2z", "body"),
            Layer("M5 4h3v1H5zM4 5h1v1H4zM1 12h1v1H1zM14 12h1v1h-1zM4 13h1v1H4zM11 13h1v1h-1z", "light"),
        ],
        "slime": [
            Layer("M7 2h2v2h1v1h2v1h1v1h1v2h1v2h1v2h-1v1H1v-1H0v-2h1V9h1V7h1V6h1V5h2V4h1z", "body"),
            Layer("M5 5h2v1H5zM4 6h1v1H4zM2 10h1v2H2z", "light"),
            Layer("M1 12h2v1h10v-1h2v1h-1v1H2v-1H1z", "shade"),
        ],
        "mushroom": [
            Layer("M5 1h6v1h2v1h1v2h1v1h1v2h-3v5h-2v1H5v-1H3V8H0V6h1V5h1V3h1V2h2z", "body"),
            Layer("M3 7h10v6h-2v1H5v-1H3zM3 3h2v2H3zM7 1h3v3H7zM11 4h2v2h-2z", "light"),
            Layer("M0 7h3v1H0zM13 7h3v1h-3z", "shade"),
        ],
        "flame": [
            Layer("M7 0h2v2h2v2h1v2h1V4h1v2h1v6h-2v1h-2v1H5v-1H3v-1H1V7h1V4h1v2h2V4h1V3h1z", "body"),
            Layer("M7 2h1v2H7zM6 4h1v1H6z", "light"),
            Layer("M4 12h2v1h4v-1h2v1h-1v1H5v-1H4zM3 1h1v2H3zM12 1h1v1h-1z", "#ffbb44"),
        ],
        "wizard": [
            Layer("M7 1h6v1h-3v1h1v2h2v1h2v1h-2v5h-1v1h-2v1H6v-1H4v-1H3V7H1V6h2V5h1V4h1V3h1V2h1z", "body"),
            Layer("M4 12h2v1h4v-1h2v1h-1v1H9v1H7v-1H5v-1H4z", "light"),
            Layer("M1 6h14v1H1z", "shade"),
            Layer("M7 2h1v1h1v1H8v1H7V4H6V3h1zM13 2h2v2h-2z", "#ffda69"),
        ],
        "astronaut": [
            Layer("M5 2h6v1h2v1h1v2h1v6h-1v1h-2v1h-1v1H5v-1H4v-1H2v-1H1V6h1V4h1V3h2z", "body"),
            Layer("M5 2h6v1h2v1h1v2h1v6h-2V6h-2V5H5v1H3v6H1V6h1V4h1V3h2zM2 12h2v1h8v-1h2v1h-2v1H4v-1H2z", "light"),
            Layer("M0 7h2v4H0zM14 7h2v4h-2zM5 5h4v1H5zM7 13h2v1H7z", "#66dfff"),
        ],
        "alien": [
            Layer("M3 1h2v2h1v1h4V3h1V1h2v2h-1v2h1v1h2v5h-2v1h-2v1h-1v1H6v-1H5v-1H3v-1H1V6h2V5h1V3H3z", "body"),
            Layer("M3 1h2v2H3zM11 1h2v2h-2zM7 5h2v1H7z", "light"),
            Layer("M1 7h2v3H1zM13 7h2v3h-2z", "shade"),
        ],
        "ninja": [
            Layer("M5 2h6v1h2v2h1v7h-2v1h-1v1H5v-1H4v-1H2V5h1V3h2z", "body"),
            Layer("M4 3h4v1H4z", "light"),
            Layer("M3 3h10v2H3zM2 10h3v1h1v2h4v-2h1v-1h3v2h-2v1h-1v1H5v-1H4v-1H2z", "shade"),
            Layer("M2 5h12v2H2zM13 4h1V3h2v2h-1v1h-2zM14 6h2v2h-1V7h-1z", "#ff5365"),
        ],
        "king": [
            Layer("M3 4h10v2h1v6h-2v1h-1v1H5v-1H4v-1H2V6h1z", "body"),
            Layer("M3 6h10v1H3zM4 12h2v1H4zM10 12h2v1h-2z", "light"),
            Layer("M2 1h1v1h1v1h1v1h1V2h1V1h2v1h1v2h1V3h1V2h1V1h1v4h-1v1H3V5H2z", "#ffce52"),
        ],
        "dj": [
            Layer("M5 2h6v1h2v2h1v7h-2v1h-1v1H5v-1H4v-1H2V5h1V3h2z", "body"),
            Layer("M5 3h5v1H5zM4 4h1v1H4z", "light"),
            Layer("M1 6h2v6H1zM13 6h2v6h-2z", "shade"),
            Layer("M5 1h6v1h2v1h1v3h1v5h-2V4h-1V3h-1V2H5v1H4v1H3v7H1V6h1V3h1V2h2z", "#67ebff"),
        ],
    ]
    static let faces: [String: [Layer]] = [
        "smile": [
            Layer("M4 7h2v3H4zM10 7h2v3h-2zM6 10h1v1h2v-1h1v1H9v1H7v-1H6z", "ink"),
        ],
        "focus": [
            Layer("M3 7h2v1h2v1H6v1H4V8H3zM13 7h-2v1H9v1h1v1h2V8h1zM7 11h2v1H7z", "ink"),
        ],
        "alarm": [
            Layer("M3 7h3v3H3zM10 7h3v3h-3zM7 10h2v3H7z", "ink"),
            Layer("M4 7h1v1H4zM11 7h1v1h-1z", "shine"),
        ],
        "sleepy": [
            Layer("M3 8h1v1h2V8h1v2H3zM9 8h1v1h2V8h1v2H9zM7 11h2v1H7z", "ink"),
        ],
        "wink": [
            Layer("M4 7h2v3H4zM10 8h2v1h1v1h-1V9h-2v1H9V9h1zM6 10h1v1h2v-1h1v1H9v1H7v-1H6z", "ink"),
        ],
        "joy": [
            Layer("M4 7h2v1h1v1H6V8H4v1H3V8h1zM10 7h2v1h1v1h-1V8h-2v1H9V8h1zM6 10h4v2H9v1H7v-1H6z", "ink"),
        ],
        "love": [
            Layer("M2 7h2v1h1V7h2v2H6v1H5v1H4v-1H3V9H2zM9 7h2v1h1V7h2v2h-1v1h-1v1h-1v-1h-1V9H9zM6 11h4v1H9v1H7v-1H6z", "ink"),
            Layer("M3 8h3v1H5v1H4V9H3zM10 8h3v1h-1v1h-1V9h-1z", "#ff4378"),
        ],
        "cool": [
            Layer("M2 7h12v1h-1v2h-1v1h-2v-1H9V8H7v2H6v1H4v-1H3V8H2zM6 12h3v-1h1v1H9v1H6z", "ink"),
            Layer("M4 8h2v1H5v1H4zM10 8h2v1h-1v1h-1z", "#69cfff"),
        ],
        "stars": [
            Layer("M4 6h1v1h1v1h1v1H6v1H5v1H4v-1H3V9H2V8h1V7h1zM11 6h1v1h1v1h1v1h-1v1h-1v1h-1v-1h-1V9H9V8h1V7h1zM7 10h2v2H7z", "ink"),
            Layer("M4 7h1v1h1v1H5v1H4V9H3V8h1zM11 7h1v1h1v1h-1v1h-1V9h-1V8h1z", "#ffdb45"),
        ],
        "tongue": [
            Layer("M3 8h1V7h2v1h1v1H6V8H4v1H3zM10 7h2v3h-2zM5 10h6v1h-1v2H6v-2H5z", "ink"),
            Layer("M7 11h2v3H7z", "#ff547f"),
        ],
        "laugh": [
            Layer("M3 7h2v1h2v1H5v1H3V9h1V8H3zM13 7h-2v1H9v1h2v1h2V9h-1V8h1zM5 10h6v2h-1v1H6v-1H5z", "ink"),
            Layer("M7 12h2v1H7z", "#ff7398"),
        ],
        "smirk": [
            Layer("M3 8h4v1H6v1H4V9H3zM9 7h3V6h1v2h-1v2h-2V8H9zM6 11h3v-1h2v1h-1v1H6z", "ink"),
        ],
        "sad": [
            Layer("M3 8h2V7h2v1H6v2H4V9H3zM13 8h-2V7H9v1h1v2h2V9h1zM6 12h1v-1h2v1h1v1H9v-1H7v1H6z", "ink"),
        ],
        "cry": [
            Layer("M3 8h1V7h2v1h1v1H3zM9 8h1V7h2v1h1v1H9zM6 11h1v-1h2v1h1v2H6z", "ink"),
            Layer("M3 9h2v4H3zM11 9h2v4h-2z", "#439eff"),
        ],
        "angry": [
            Layer("M3 6h2v1h1v1h1v2H4V8H3zM13 6h-2v1h-1v1H9v2h3V8h1zM5 12h1v-1h4v1h1v1H5z", "ink"),
        ],
        "dizzy": [
            Layer("M3 7h1v1H3zM5 7h1v1H5zM4 8h1v1H4zM3 9h1v1H3zM5 9h1v1H5zM10 7h1v1h-1zM12 7h1v1h-1zM11 8h1v1h-1zM10 9h1v1h-1zM12 9h1v1h-1zM6 11h2v1h2v1H8v-1H6z", "ink"),
        ],
        "flat": [
            Layer("M3 8h4v1H3zM9 8h4v1H9zM6 11h4v1H6z", "ink"),
        ],
        "nervous": [
            Layer("M4 7h1v3H4zM10 7h1v3h-1zM5 11h1v-1h1v1h2v-1h1v1h1v1H5z", "ink"),
            Layer("M13 5h1v2h1v2h-3V7h1z", "#439eff"),
        ],
    ]
}
