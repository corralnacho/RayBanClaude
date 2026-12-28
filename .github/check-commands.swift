
func check(_ said: String, _ expected: VoiceCommand?) {
    let got = VoiceCommand.parse(said)
    print(got == expected ? "ok  " : "FAIL", said, "->", String(describing: got))
    if got != expected { failures += 1 }
}
func image(_ said: String, _ expected: Bool) {
    let got = VisionIntent.needsImage(said)
    let fine = got == expected
    print(fine ? "ok  " : "FAIL", said, "-> image", got)
    if !fine { failures += 1 }
}
var failures = 0
check("Repetí", .repeatAnswer); check("Más despacio.", .slower); check("Más rápido", .faster); check("Pará", .stop)
check("Modo en vivo", .startLive); check("Apagá el modo en vivo", .stopLive); check("Dejá de vigilar", .stopWatching)
check("Avisame cuando aparezca un perro", .startWatching(goal: "aparezca un perro"))
check("Vigilá y avisame cuando llegue el año nuevo", .startWatching(goal: "cuando llegue el año nuevo"))
check("¿Qué hora es?", nil); check("Para mañana, ¿va a llover?", nil); check("¿Cómo se resuelve esto?", nil); check("Contame un chiste", nil)
image("¿Qué estoy viendo?", true); image("Mirá esto y decime qué es", true)
image("Leé este ejercicio y ayudame", true); image("¿Qué dice el cartel?", true)
image("¿Va a llover mañana?", false); image("¿Qué hora es?", false); image("¿Qué temperatura hace en Villa Ballester?", false)
image("¿Cuál es la mejor jugada en este tablero?", true); image("Contame un chiste", false)
image("Guardá esto en Historia", true); image("Guardá el pizarrón", true); image("Anotá esto", true)
check("Modo estudio", .mode("estudio")); check("Pasá al modo inglés", .mode("ingles")); check("Cambiá a modo traductor.", .mode("traductor")); check("Study mode", .mode("study"))
check("Switch to Spanish mode", .mode("spanish")); check("Exit English mode", .mode("general")); check("¿Qué modo de cocción uso?", nil); check("Activá el modo en vivo", .startLive)
check("En silencio", .silent(true)); check("Modo silencio", .silent(true)); check("Con voz", .silent(false)); check("Silencio", .stop)
check("Sumá otra foto", .addPhoto); check("Sumá una foto.", .addPhoto); check("Borrá las fotos", .dropPhotos); check("Sumá dos más dos", nil)
func same(_ said: String, _ expected: Bool) { let got = VisionIntent.isAboutLastImage(said); print(got == expected ? "ok  " : "FAIL", said, "-> same photo", got); if got != expected { failures += 1 } }
same("Traducilo", true); same("Explicame la parte de abajo", true); same("Leé lo de abajo", true); same("¿Qué dice este cartel?", false); same("Leé el cartel de nuevo", false); same("Leé esto otra vez", false); same("Explicame de nuevo", true); same("Explicalo otra vez", true); same("Mirá de nuevo", false); same("Sacá otra foto", false)
print("confirm", ConfirmWord.matches("Confirmo.", word: "confirm"), ConfirmWord.matches("No confirmo", word: "confirm"))
if failures > 0 || !ConfirmWord.matches("Confirmo.", word: "confirm") || ConfirmWord.matches("No confirmo", word: "confirm") { print("FAILURES", failures) }
