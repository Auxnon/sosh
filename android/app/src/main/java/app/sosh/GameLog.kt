package app.sosh

import androidx.compose.runtime.mutableStateListOf
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * What the world and the app have said lately, for the log screen
 * (`LogScreen`): the game page's console (the engine's and the game's own
 * errors), and our own comings and goings. Only on this device, only while
 * the app runs, and never with a session in it. Use from the UI thread.
 */
object GameLog {
    data class Line(val at: String, val bad: Boolean, val text: String, val times: Int = 1)

    private const val KEEP = 400
    private const val LONGEST = 600
    val lines = mutableStateListOf<Line>()

    fun add(text: String, bad: Boolean = false) {
        val clean = redact(text).trim().take(LONGEST)
        if (clean.isEmpty()) return
        val at = SimpleDateFormat("HH:mm:ss", Locale.US).format(Date())
        // an error every frame is one line, counted
        for (i in lines.indices.reversed().take(6)) {
            val was = lines[i]
            if (was.text == clean) {
                lines[i] = was.copy(at = at, times = was.times + 1)
                return
            }
        }
        lines.add(Line(at, bad, clean))
        if (lines.size > KEEP) lines.removeRange(0, lines.size - KEEP)
    }

    /** Sessions and tickets out of anything that might be shown or shared. */
    fun redact(text: String): String =
        text.replace(Regex("(sosh-token/|token=|ticket=|Bearer |code=)[A-Za-z0-9._~%+/=-]+"), "$1…")

    fun text(about: String): String =
        about + "\n\n" + lines.joinToString("\n") { l -> "${l.at} ${if (l.bad) "! " else ""}${l.text}${if (l.times > 1) "  (x${l.times})" else ""}" }
}
