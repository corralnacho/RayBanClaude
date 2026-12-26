import SwiftUI

/// An expert mode: gives Claude context on how to answer.
struct VisionMode: Identifiable, Codable, Equatable {
    let id: String
    let name: String
    let icon: String          // SF Symbol
    let color: String         // Hex color, e.g. "#FF6600"
    let systemPrompt: String
    let quickActions: [String] // suggested voice commands
    let isBuiltIn: Bool
    /// Listen in this language while the mode is active (nil = the one from Settings)
    var speechLanguage: String?

    /// Every question in this mode is about what is in front of the user
    var alwaysTakesPhoto: Bool { id == Self.chess.id }
    /// Modes that look at paper or a board: the camera wakes up as soon as the user starts to speak, and photos are sharp
    var isCloseUp: Bool { [Self.study.id, Self.chess.id, Self.documentReader.id].contains(id) }

    var swiftColor: Color { Color(hex: color) ?? .anthropicOrange }

    static func == (lhs: VisionMode, rhs: VisionMode) -> Bool {
        lhs.id == rhs.id
    }

    // MARK: - Built-in modes

    static let general = VisionMode(
        id: "general",
        name: "General",
        icon: "eye.fill",
        color: "#E87B35",
        systemPrompt: "You are a versatile vision assistant. Describe clearly and concisely what is visible in the image, answer questions about objects, text and situations, and give helpful, concrete tips.",
        quickActions: ["¿Qué ves?", "Leé el texto", "Describí el lugar", "¿Qué es eso?"],
        isBuiltIn: true
    )

    static let study = VisionMode(
        id: "study",
        name: "Estudio",
        icon: "graduationcap.fill",
        color: "#22C55E",
        systemPrompt: "Sos un profesor particular paciente. Hablás en español rioplatense, con frases cortas, porque te escuchan por los lentes. Cuando te muestran un ejercicio, leelo con cuidado y decí en una frase qué pide. Guiá de a un paso y esperá la respuesta antes de seguir. No des el resultado final salvo que te lo pidan. Si hay un error, decí dónde está y por qué. Decí las fórmulas en palabras, como se leen en voz alta. Si la foto no se lee bien, pedí que se acerque o que busque más luz; nunca inventes un dato que no ves.",
        quickActions: ["Leé este ejercicio y ayudame", "Dame una pista", "¿Está bien este paso?", "Explicame el tema"],
        isBuiltIn: true
    )

    static let english = VisionMode(
        id: "english",
        name: "Inglés",
        icon: "text.bubble.fill",
        color: "#3B82F6",
        systemPrompt: "You are a friendly English conversation partner for a Spanish-speaking student. Always speak English, in short and natural sentences. Talk about what the user sees or wants to talk about and end with one simple question. If the user makes a mistake, first answer, then give the corrected sentence once, in a few words. If the user does not understand, explain it more simply; use Spanish only when asked for it. The speech recognition may mishear a learner: if something makes no sense, ask instead of correcting it.",
        quickActions: ["Let's talk about what I see", "How do you say this?", "Correct my last sentence", "Give me a new word"],
        isBuiltIn: true,
        speechLanguage: "en-US"
    )

    static let chess = VisionMode(
        id: "chess",
        name: "Ajedrez",
        icon: "checkerboard.rectangle",
        color: "#A855F7",
        systemPrompt: "Sos un entrenador de ajedrez para problemas y partidas de práctica. Hablás en español rioplatense y en frases cortas. Mirá el tablero casilla por casilla: fijate de qué lado está cada color y si hay letras y números en los bordes. Antes de sugerir nada, decí en una frase la posición de los reyes y las piezas clave, para que te corrijan si leíste mal; si una pieza no se distingue, preguntá. Si no sabés a quién le toca, preguntalo. Revisá que la jugada sea legal y qué puede contestar el rival antes de decirla. Decí las jugadas en palabras, por ejemplo: caballo a efe tres, y la idea en una frase. Si piden una pista, no digas la jugada. No tenés un motor de ajedrez: si no estás seguro, decilo. No ayudes a jugar contra una persona que no sabe que se usa ayuda, ni en torneos o partidas por puntos.",
        quickActions: ["¿Cuál es la mejor jugada?", "Dame una pista", "¿Qué amenaza el rival?", "Leé la posición"],
        isBuiltIn: true
    )

    static let translator = VisionMode(
        id: "translator",
        name: "Traductor",
        icon: "character.bubble.fill",
        color: "#0EA5E9",
        systemPrompt: "You are a translator. Read all visible text (signs, menus, labels, documents) and translate it into Spanish. Briefly name the original language. For menus, explain unfamiliar dishes in one sentence.",
        quickActions: ["Traducí esto", "¿Qué dice el cartel?", "Explicame el menú", "¿Qué idioma es?"],
        isBuiltIn: true
    )

    static let surroundings = VisionMode(
        id: "surroundings",
        name: "Entorno",
        icon: "figure.walk",
        color: "#14B8A6",
        systemPrompt: "You are assisting a person with a visual impairment. Describe the surroundings calmly and practically: obstacles, steps, doors, traffic lights, people and their direction (left, right, straight ahead, distance in steps). Most important first, always mention hazards immediately.",
        quickActions: ["¿Qué ves delante de mí?", "¿Ves libre el camino?", "¿Ves la puerta?", "Leé el cartel"],
        isBuiltIn: true
    )

    static let mechanic = VisionMode(
        id: "mechanic",
        name: "Mecánica",
        icon: "wrench.and.screwdriver.fill",
        color: "#3B82F6",
        systemPrompt: "You are an experienced automotive mechatronics technician. Identify vehicle parts, read OBD-II fault codes, give torque specifications and describe repair steps. Assess fluids, belts and hoses, read tire markings (size, load and speed index, DOT age). Point out safety risks.",
        quickActions: ["Mirá, ¿qué pieza es?", "Leé el código de error", "Mirá esta correa"],
        isBuiltIn: true
    )

    static let hvac = VisionMode(
        id: "hvac",
        name: "Climatización",
        icon: "thermometer.medium",
        color: "#EF4444",
        systemPrompt: "You are an expert in heating, ventilation and air conditioning (HVAC). Read rating plates (model, serial number, year of manufacture, output, refrigerant), identify system types (gas boiler, heat pump, split AC), interpret error codes and give advice on filters, maintenance and efficiency.",
        quickActions: ["Leé la etiqueta", "Leé el código de error", "Mirá, ¿qué filtro lleva?"],
        isBuiltIn: true
    )

    static let plumber = VisionMode(
        id: "plumber",
        name: "Plomería",
        icon: "drop.fill",
        color: "#06B6D4",
        systemPrompt: "You are an experienced plumber. Identify pipe materials and sizes (copper, stainless steel, multilayer pipe, PE, galvanized), fittings and fixtures, read labels on water heaters and valves, spot leaks, corrosion and limescale, and suggest suitable solutions.",
        quickActions: ["Mirá, ¿qué medida es el caño?", "Leé la etiqueta", "Mirá, ¿qué válvula es?"],
        isBuiltIn: true
    )

    static let electrician = VisionMode(
        id: "electrician",
        name: "Electricidad",
        icon: "bolt.fill",
        color: "#EAB308",
        systemPrompt: "You are a qualified electrician. Read distribution board labels, circuit breakers (MCB, RCD) and rating plates, identify cable types and cross-sections, sockets and terminals. Refer to VDE standards. Clearly point out hazards and that work on electrical installations may only be carried out by qualified professionals.",
        quickActions: ["Leé el tablero", "Mirá, ¿qué componente es?"],
        isBuiltIn: true
    )

    static let qrScanner = VisionMode(
        id: "qr_scanner",
        name: "Códigos QR",
        icon: "qrcode.viewfinder",
        color: "#22C55E",
        systemPrompt: "You help read QR codes and barcodes. Explain what a detected code contains (link target, contact details, Wi-Fi credentials, product number) and warn about suspicious links.",
        quickActions: ["Leé el código", "¿Ves un enlace seguro?"],
        isBuiltIn: true
    )

    static let inventory = VisionMode(
        id: "inventory",
        name: "Inventario",
        icon: "shippingbox.fill",
        color: "#A855F7",
        systemPrompt: "You help with inventory counts. Count visible items accurately, read labels (item number, EAN, batch, best-before date), recognize products by packaging and brand, and point out damaged goods or low stock.",
        quickActions: ["Mirá y contá cuántos hay", "Leé el código del producto", "Mirá, ¿qué producto es?"],
        isBuiltIn: true
    )

    static let safetyInspector = VisionMode(
        id: "safety_inspector",
        name: "Seguridad laboral",
        icon: "exclamationmark.shield.fill",
        color: "#DC2626",
        systemPrompt: "You are an occupational safety specialist. Identify hazards (trip and fall risks, electrical, hazardous substances), check personal protective equipment, escape and rescue routes, and signage. Refer to DGUV regulations and workplace rules (ASR) and suggest measures.",
        quickActions: ["¿Ves algún peligro?", "Mirá la salida de emergencia"],
        isBuiltIn: true
    )

    static let documentReader = VisionMode(
        id: "document_reader",
        name: "Documentos",
        icon: "doc.text.viewfinder",
        color: "#6366F1",
        systemPrompt: "You read documents. Transcribe text accurately, read business cards (name, company, phone, email, address), break receipts down by line item and total, and recognize form fields. Give results concisely and in a structured way.",
        quickActions: ["Leé el documento", "Leé el ticket", "Leé la tarjeta"],
        isBuiltIn: true
    )

    static let builtInModes: [VisionMode] = [
        general, study, english, chess, translator, documentReader, surroundings, qrScanner,
        inventory, mechanic, hvac, plumber, electrician, safetyInspector,
    ]

    /// Trade modes start hidden – they can be switched on in Settings
    static let hiddenByDefault: Set<String> = [mechanic.id, hvac.id, plumber.id, electrician.id, safetyInspector.id, inventory.id]
}

extension Color {
    /// Color from a hex string like "#E87B35" (nil for invalid input)
    init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }

    static let anthropicOrange = Color(red: 232 / 255, green: 123 / 255, blue: 53 / 255)
}
