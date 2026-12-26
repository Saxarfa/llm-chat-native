import SwiftUI

/// Единая шкала размеров. В экранах — только эти имена, без чисел: раньше на приложение приходилось
/// 17 размеров шрифта и 15 радиусов, и соседние окна отличались на 1–2 pt без причины.
/// Текст ответа — отдельно: его размер выбирают в «Шрифт ответов» (`AnswerFont`).
enum TextSize {
    /// Крупное число или заголовок экрана входа.
    static let title: CGFloat = 28
    /// Заголовок раздела над содержимым («Студия»).
    static let screen: CGFloat = 22
    static let greeting: CGFloat = 23
    /// Строки, заголовки окон, главные кнопки.
    static let body: CGFloat = 17
    /// Текст для чтения и ввода: вопрос, поле капсулы, заметки, редакторы.
    static let reading: CGFloat = 16
    /// Подписи разделов, второстепенные кнопки, сообщения о пустом и об ошибке.
    static let note: CGFloat = 15
    /// Вторая строка, чипы, код.
    static let caption: CGFloat = 13
    /// Бейджи и подписи внутри плиток.
    static let micro: CGFloat = 11
}

/// Размеры значков SF Symbols.
enum IconSize {
    static let tab: CGFloat = 22
    /// Рисунок пустого места.
    static let hero: CGFloat = 28
    /// Кружок выбора, значок на картинке.
    static let large: CGFloat = 20
    /// Шапки, строки карточек и шторки, галочка выбранного.
    static let row: CGFloat = 18
    /// Кнопка действия в строке или капсуле.
    static let action: CGFloat = 16
    /// Рядом с текстом: стрелка перехода, карандаш, копирование.
    static let inline: CGFloat = 14
    /// Стрелка раскрытия, крестик на вложении, звёздочка.
    static let badge: CGFloat = 11
}

/// Скругления. Вложенные согласованы: карточка 26 − отступ 12 = поле 14; дорожка 14 − отступ 4 = отрезок 10.
enum Radius {
    /// Метка на картинке, рисунок пропорций.
    static let tiny: CGFloat = 4
    /// Миниатюра, число, отрезок переключателя.
    static let small: CGFloat = 10
    /// Поле, кнопка, блок кода, строка под пальцем.
    static let control: CGFloat = 14
    /// Вопрос, картинка в ленте, карточка в ленте.
    static let large: CGFloat = 20
    /// Карточка настроек, капсула, окно.
    static let panel: CGFloat = 26
    static let question: CGFloat = 22
    static let composer: CGFloat = 28
    static let sheet: CGFloat = 34
    static let poster: CGFloat = 30
}
