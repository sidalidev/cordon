package dev.sidali.cordon

import android.os.Build
import android.view.HapticFeedbackConstants
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.ExperimentalTextApi
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontVariation
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp

/*
 * The one place for colors, sizes, type, springs and the shared components.
 * Colors are the sidali.dev palette ("Miel du Champsaur"). Cordon's own color is Encre (#1F2A22),
 * the ink of the family, in the icon and in the app. One green is kept for what is live: the cable
 * and the dot while the connection is shared. Screens never pick a raw color: they ask
 * Tokens.colors for a role.
 */
object Tokens {
    // 4 dp grid
    val space4 = 4.dp
    val space8 = 8.dp
    val space12 = 12.dp
    val space16 = 16.dp
    val space20 = 20.dp
    val space24 = 24.dp
    val space32 = 32.dp

    val gutter = 24.dp
    val cardRadius = 24.dp
    val cardPadding = 20.dp
    val cardGap = 14.dp
    val buttonRadius = 14.dp
    val buttonHeight = 54.dp
    val textWidth = 320.dp
    val dot = 12.dp
    val check = 28.dp
    val hairline = 1.dp
    /** Smallest height of anything tappable. */
    val touchTarget = 48.dp
    /** The drawing at the top of the screen: a computer, a cable, a phone. */
    val heroHeight = 150.dp
    val heroStroke = 3.dp
    /** How long a dot takes to travel the cable while sharing. */
    const val heroLoopMs = 1800

    /** Tinted (secondary) buttons: the role color at 12 %. */
    const val tintAlpha = 0.12f
    /** A disabled action. */
    const val disabledAlpha = 0.38f

    const val pressedScale = 0.97f
    const val pressedAlpha = 0.85f
    /** Press feedback: quick and slightly bouncy, interruptible. */
    const val pressDamping = 0.55f
    const val pressStiffness = 900f
    const val fadeInMs = 300
    const val fadeOutMs = 200
    const val pulseMs = 1400
    /** The ring that leaves a live dot: how far it grows, and how strong it starts. */
    const val haloScale = 2.6f
    const val haloAlpha = 0.45f
    /** How often the traffic figures are read again. */
    const val refreshMs = 1000L

    /** The roles the screens use. */
    val colors: Roles
        @Composable @ReadOnlyComposable get() = LocalRoles.current
}

/**
 * The palette, as plain ARGB values so a unit test can check every text and background pair against
 * WCAG AA (ContrastTest). These and the launch window colors in res/ are the only literal colors.
 */
object Palette {
    // sidali.dev family
    const val INK = 0xFF1F2A22L
    const val CREAM = 0xFFFBF7EFL
    const val HONEY = 0xFFE9A23BL

    /** The green of a cable that carries the connection. Nothing else in the app is green. */
    const val LIVE = 0xFF17803FL

    object Light {
        const val PAGE = CREAM
        const val CARD = 0xFFFFFFFFL
        const val RAISED = 0xFFF2ECE0L
        const val HAIRLINE = 0xFFE6DECFL
        const val OUTLINE = 0xFF7D8C82L
        const val TEXT = INK
        const val SECONDARY = 0xFF4A5A4FL
        const val ACCENT = INK
        const val ON_ACCENT = CREAM
        const val SUCCESS = LIVE
        const val ON_SUCCESS = 0xFFFFFFFFL
        const val WARNING = 0xFF8A5100L
        const val DANGER = 0xFFB3261EL
        const val ON_DANGER = 0xFFFFFFFFL
    }

    object Dark {
        const val PAGE = 0xFF12201AL
        const val CARD = 0xFF1C2E26L
        const val RAISED = 0xFF263B31L
        const val HAIRLINE = 0xFF2E4539L
        const val OUTLINE = 0xFF7F978AL
        const val TEXT = 0xFFF3F0E8L
        const val SECONDARY = 0xFF9FB3A8L
        /** Ink on a dark page is cream. */
        const val ACCENT = TEXT
        const val ON_ACCENT = PAGE
        /** The live green, brighter: the dark page is green too, and it has to stand out on it. */
        const val SUCCESS = 0xFF5FE39AL
        const val ON_SUCCESS = PAGE
        const val WARNING = 0xFFFFB86BL
        const val DANGER = 0xFFFFB4ABL
        const val ON_DANGER = 0xFF690005L
    }
}

/** What each color is for. */
@Immutable
class Roles(
    /** Page behind the cards. */
    val page: Color,
    /** Cards. */
    val card: Color,
    /** One step above a card. */
    val raised: Color,
    /** Dividers. */
    val hairline: Color,
    /** Something that is off: an empty ring, a still dot. */
    val outline: Color,
    val text: Color,
    val secondaryText: Color,
    /** The one filled action per screen, links, and tinted buttons. */
    val accent: Color,
    val onAccent: Color,
    /** Sharing: the green of a live cable. */
    val success: Color,
    val onSuccess: Color,
    /** Something still needs doing. */
    val warning: Color,
    /** Something went wrong. */
    val danger: Color,
    val onDanger: Color,
    val honey: Color,
)

private val LocalRoles = staticCompositionLocalOf<Roles> { error("CordonTheme is missing") }

private fun c(argb: Long) = Color(argb)

private fun roles(dark: Boolean): Roles = if (dark) with(Palette.Dark) {
    Roles(
        page = c(PAGE), card = c(CARD), raised = c(RAISED), hairline = c(HAIRLINE), outline = c(OUTLINE),
        text = c(TEXT), secondaryText = c(SECONDARY), accent = c(ACCENT), onAccent = c(ON_ACCENT),
        success = c(SUCCESS), onSuccess = c(ON_SUCCESS), warning = c(WARNING), danger = c(DANGER), onDanger = c(ON_DANGER),
        honey = c(Palette.HONEY),
    )
} else with(Palette.Light) {
    Roles(
        page = c(PAGE), card = c(CARD), raised = c(RAISED), hairline = c(HAIRLINE), outline = c(OUTLINE),
        text = c(TEXT), secondaryText = c(SECONDARY), accent = c(ACCENT), onAccent = c(ON_ACCENT),
        success = c(SUCCESS), onSuccess = c(ON_SUCCESS), warning = c(WARNING), danger = c(DANGER), onDanger = c(ON_DANGER),
        honey = c(Palette.HONEY),
    )
}

/** The Material scheme behind the few Material components (switch, text field), from the same roles. */
private fun scheme(r: Roles, dark: Boolean) = if (dark) darkColorScheme(
    primary = r.accent, onPrimary = r.onAccent, primaryContainer = r.raised, onPrimaryContainer = r.text,
    secondary = r.accent, onSecondary = r.onAccent, tertiary = r.honey, onTertiary = c(Palette.INK),
    background = r.page, onBackground = r.text, surface = r.page, onSurface = r.text,
    surfaceVariant = r.raised, onSurfaceVariant = r.secondaryText, surfaceContainerHighest = r.raised,
    surfaceContainer = r.card, surfaceContainerHigh = r.raised, surfaceContainerLow = r.card,
    outline = r.outline, outlineVariant = r.hairline, error = r.danger, onError = r.onDanger,
) else lightColorScheme(
    primary = r.accent, onPrimary = r.onAccent, primaryContainer = r.raised, onPrimaryContainer = r.text,
    secondary = r.accent, onSecondary = r.onAccent, tertiary = r.honey, onTertiary = c(Palette.INK),
    background = r.page, onBackground = r.text, surface = r.page, onSurface = r.text,
    surfaceVariant = r.raised, onSurfaceVariant = r.secondaryText, surfaceContainerHighest = r.raised,
    surfaceContainer = r.card, surfaceContainerHigh = r.raised, surfaceContainerLow = r.card,
    outline = r.outline, outlineVariant = r.hairline, error = r.danger, onError = r.onDanger,
)

/*
 * Type: Bricolage Grotesque for titles (700, tracking -2 %), Figtree for everything else. Both are
 * variable fonts under the SIL Open Font License, bundled in res/font (licenses in assets/licenses).
 * Sizes are in sp, so the system text size is respected.
 */
@OptIn(ExperimentalTextApi::class)
private fun bricolage(opticalSize: Float) = FontFamily(
    Font(
        R.font.bricolage_grotesque, FontWeight.Bold,
        variationSettings = FontVariation.Settings(
            FontWeight.Bold, FontStyle.Normal, FontVariation.Setting("opsz", opticalSize), FontVariation.width(100f),
        ),
    ),
)

private val Display = bricolage(48f)
private val Title = bricolage(18f)

@OptIn(ExperimentalTextApi::class)
private fun figtree(w: FontWeight) = Font(R.font.figtree, w, variationSettings = FontVariation.Settings(w, FontStyle.Normal))
private val Body = FontFamily(figtree(FontWeight.Normal), figtree(FontWeight.Medium), figtree(FontWeight.SemiBold), figtree(FontWeight.Bold))

private val TitleTracking = (-0.02).em

private val CordonType = Typography(
    displaySmall = TextStyle(fontFamily = Display, fontSize = 40.sp, fontWeight = FontWeight.Bold, letterSpacing = TitleTracking, lineHeight = 46.sp),
    headlineLarge = TextStyle(fontFamily = Display, fontSize = 34.sp, fontWeight = FontWeight.Bold, letterSpacing = TitleTracking, lineHeight = 40.sp),
    titleMedium = TextStyle(fontFamily = Title, fontSize = 18.sp, fontWeight = FontWeight.Bold, letterSpacing = TitleTracking, lineHeight = 23.sp),
    bodyLarge = TextStyle(fontFamily = Body, fontSize = 17.sp, lineHeight = 24.sp),
    bodyMedium = TextStyle(fontFamily = Body, fontSize = 15.sp, lineHeight = 21.sp),
    bodySmall = TextStyle(fontFamily = Body, fontSize = 13.sp, lineHeight = 18.sp),
    labelLarge = TextStyle(fontFamily = Body, fontSize = 17.sp, fontWeight = FontWeight.SemiBold),
    labelMedium = TextStyle(fontFamily = Body, fontSize = 15.sp, fontWeight = FontWeight.SemiBold),
    labelSmall = TextStyle(fontFamily = Body, fontSize = 12.sp, fontWeight = FontWeight.Bold, letterSpacing = 0.06.em),
)

@Composable
fun CordonTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val r = remember(dark) { roles(dark) }
    val s = remember(r, dark) { scheme(r, dark) }
    val shapes = Shapes(large = RoundedCornerShape(Tokens.cardRadius))
    CompositionLocalProvider(LocalRoles provides r) {
        MaterialTheme(colorScheme = s, typography = CordonType, shapes = shapes) {
            Surface(color = r.page, contentColor = r.text, content = content)
        }
    }
}

/**
 * Apple-like press: shrinks to 0.97 on a spring from the first frame, no Material ripple, and a light
 * tick through the view (so the system "touch feedback" setting is respected).
 */
fun Modifier.pressable(
    role: Role = Role.Button,
    haptic: Int = HapticFeedbackConstants.CLOCK_TICK,
    onClickLabel: String? = null,
    onClick: () -> Unit,
): Modifier = composed {
    val src = remember { MutableInteractionSource() }
    val pressed by src.collectIsPressedAsState()
    val view = LocalView.current
    val s by animateFloatAsState(
        if (pressed) Tokens.pressedScale else 1f,
        spring(dampingRatio = Tokens.pressDamping, stiffness = Tokens.pressStiffness),
        label = "press",
    )
    this
        .graphicsLayer { scaleX = s; scaleY = s; alpha = if (pressed) Tokens.pressedAlpha else 1f }
        .clickable(interactionSource = src, indication = null, role = role, onClickLabel = onClickLabel) {
            view.performHapticFeedback(haptic)
            onClick()
        }
}

/** Rounded card, no shadow. */
@Composable
fun Card(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(
        modifier.fillMaxWidth().clip(RoundedCornerShape(Tokens.cardRadius)).background(Tokens.colors.card).padding(Tokens.cardPadding),
        content = content,
    )
}

/** Small uppercase label at the top of a card. */
@Composable
fun SectionLabel(text: String) {
    Text(text.uppercase(), style = MaterialTheme.typography.labelSmall, color = Tokens.colors.secondaryText)
}

/** Large filled action: one per screen. */
@Composable
fun PrimaryButton(text: String, modifier: Modifier = Modifier, onClick: () -> Unit) {
    Box(
        modifier.fillMaxWidth().height(Tokens.buttonHeight)
            .pressable(haptic = HapticFeedbackConstants.CONFIRM, onClick = onClick)
            .clip(RoundedCornerShape(Tokens.buttonRadius)).background(Tokens.colors.accent),
        contentAlignment = Alignment.Center,
    ) { Text(text, color = Tokens.colors.onAccent, style = MaterialTheme.typography.labelLarge) }
}

/** Small tinted capsule (the accent at 12 %), for an action inside a row. */
@Composable
fun Capsule(text: String, onClick: () -> Unit) {
    Box(
        Modifier.heightIn(min = Tokens.touchTarget).pressable(onClick = onClick), contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.clip(RoundedCornerShape(50)).background(Tokens.colors.accent.copy(alpha = Tokens.tintAlpha))
                .padding(horizontal = Tokens.space16, vertical = Tokens.space8),
        ) { Text(text, color = Tokens.colors.accent, style = MaterialTheme.typography.labelMedium) }
    }
}

/** Plain text link, centered. Underlined: the app's color is ink, like the text around it. */
@Composable
fun TextLink(text: String, onClick: () -> Unit) {
    Text(
        text, style = MaterialTheme.typography.labelMedium.copy(textDecoration = TextDecoration.Underline), color = Tokens.colors.accent,
        modifier = Modifier.pressable(onClick = onClick).padding(vertical = Tokens.space8),
    )
}

/**
 * Status dot. It is always there at full strength: when [live], a ring of the same color leaves it
 * and fades, so the dot itself never dims.
 */
@Composable
fun StatusDot(color: Color, live: Boolean) {
    val t = rememberInfiniteTransition(label = "dot")
    val wave by t.animateFloat(
        0f, 1f, infiniteRepeatable(tween(Tokens.pulseMs, easing = FastOutSlowInEasing), RepeatMode.Restart), label = "wave",
    )
    Box(Modifier.size(Tokens.dot), contentAlignment = Alignment.Center) {
        if (live) {
            Box(
                Modifier.size(Tokens.dot)
                    .graphicsLayer {
                        val grown = 1f + (Tokens.haloScale - 1f) * wave
                        scaleX = grown
                        scaleY = grown
                        alpha = Tokens.haloAlpha * (1f - wave)
                    }
                    .clip(CircleShape).background(color),
            )
        }
        Box(Modifier.size(Tokens.dot).clip(CircleShape).background(color))
    }
}
