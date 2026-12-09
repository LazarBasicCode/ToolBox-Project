package id.toolpack.toolbox.ui.components

import android.os.Build
import androidx.compose.foundation.shape.CornerBasedShape
import androidx.compose.ui.unit.LayoutDirection
import com.kyant.backdrop.BackdropEffectScope
import com.kyant.backdrop.effects.runtimeShaderEffect

/*
 * Lensa refraktif dengan dispersi warna 7 spektrum (merah, oranye, kuning, hijau, cyan, biru, ungu).
 *
 * Shader AGSL di bawah diadaptasi dari library AndroidLiquidGlass (Kyant0), lisensi Apache 2.0:
 * https://github.com/Kyant0/AndroidLiquidGlass
 * Satu-satunya perubahan: `chromaticAberration` yang di library dikunci 1.0 di sini menjadi
 * kekuatan dispersi yang bisa diatur (0 = tanpa dispersi, 1 = bawaan library, >1 = lebih kuat).
 * Lihat NOTICE.md.
 */
private const val RoundedRectSdf = """
float radiusAt(float2 coord, float4 radii) {
    if (coord.x >= 0.0) {
        if (coord.y <= 0.0) return radii.y;
        else return radii.z;
    } else {
        if (coord.y <= 0.0) return radii.x;
        else return radii.w;
    }
}

float sdRoundedRect(float2 coord, float2 halfSize, float radius) {
    float2 cornerCoord = abs(coord) - (halfSize - float2(radius));
    float outside = length(max(cornerCoord, 0.0)) - radius;
    float inside = min(max(cornerCoord.x, cornerCoord.y), 0.0);
    return outside + inside;
}

float2 gradSdRoundedRect(float2 coord, float2 halfSize, float radius) {
    float2 cornerCoord = abs(coord) - (halfSize - float2(radius));
    if (cornerCoord.x >= 0.0 || cornerCoord.y >= 0.0) {
        return sign(coord) * normalize(max(cornerCoord, 0.0));
    } else {
        float gradX = step(cornerCoord.y, cornerCoord.x);
        return sign(coord) * float2(gradX, 1.0 - gradX);
    }
}
"""

private const val DispersionLensShader = """
uniform shader content;

uniform float2 size;
uniform float2 offset;
uniform float4 cornerRadii;
uniform float refractionHeight;
uniform float refractionAmount;
uniform float depthEffect;
uniform float chromaticAberration;

$RoundedRectSdf

float circleMap(float x) {
    return 1.0 - sqrt(1.0 - x * x);
}

half4 main(float2 coord) {
    float2 halfSize = size * 0.5;
    float2 centeredCoord = (coord + offset) - halfSize;
    float radius = radiusAt(coord, cornerRadii);

    float sd = sdRoundedRect(centeredCoord, halfSize, radius);
    if (-sd >= refractionHeight) {
        return content.eval(coord);
    }
    sd = min(sd, 0.0);

    float d = circleMap(1.0 - -sd / refractionHeight) * refractionAmount;
    float gradRadius = min(radius * 1.5, min(halfSize.x, halfSize.y));
    float2 grad = normalize(gradSdRoundedRect(centeredCoord, halfSize, gradRadius) + depthEffect * normalize(centeredCoord));

    float2 refractedCoord = coord + d * grad;
    float dispersionIntensity = chromaticAberration * ((centeredCoord.x * centeredCoord.y) / (halfSize.x * halfSize.y));
    float2 dispersedCoord = d * grad * dispersionIntensity;

    half4 color = half4(0.0);

    half4 red = content.eval(refractedCoord + dispersedCoord);
    color.r += red.r / 3.5;
    color.a += red.a / 7.0;

    half4 orange = content.eval(refractedCoord + dispersedCoord * (2.0 / 3.0));
    color.r += orange.r / 3.5;
    color.g += orange.g / 7.0;
    color.a += orange.a / 7.0;

    half4 yellow = content.eval(refractedCoord + dispersedCoord * (1.0 / 3.0));
    color.r += yellow.r / 3.5;
    color.g += yellow.g / 3.5;
    color.a += yellow.a / 7.0;

    half4 green = content.eval(refractedCoord);
    color.g += green.g / 3.5;
    color.a += green.a / 7.0;

    half4 cyan = content.eval(refractedCoord - dispersedCoord * (1.0 / 3.0));
    color.g += cyan.g / 3.5;
    color.b += cyan.b / 3.0;
    color.a += cyan.a / 7.0;

    half4 blue = content.eval(refractedCoord - dispersedCoord * (2.0 / 3.0));
    color.b += blue.b / 3.0;
    color.a += blue.a / 7.0;

    half4 purple = content.eval(refractedCoord - dispersedCoord);
    color.r += purple.r / 7.0;
    color.b += purple.b / 3.0;
    color.a += purple.a / 7.0;

    return color;
}
"""

/**
 * Pengganti `lens(..., chromaticAberration = true)` dengan kekuatan dispersi [dispersion]
 * yang bisa diatur. Urutan efek tetap: color filter, blur, lalu lensa.
 * Hanya berlaku di Android 13+ dan hanya untuk bentuk [CornerBasedShape].
 */
fun BackdropEffectScope.lensDispersion(
    refractionHeight: Float,
    refractionAmount: Float,
    depthEffect: Boolean = false,
    dispersion: Float = 1f,
) {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
    if (refractionHeight <= 0f || refractionAmount <= 0f) return
    val cornerShape = shape as? CornerBasedShape ?: return

    // Sama seperti lens() bawaan: padding hasil blur dikurangi tinggi refraksi.
    if (padding > 0f) {
        padding = (padding - refractionHeight).coerceAtLeast(0f)
    }

    val sz = size
    val maxRadius = sz.minDimension / 2f
    val ltr = layoutDirection == LayoutDirection.Ltr
    val topLeft = (if (ltr) cornerShape.topStart else cornerShape.topEnd).toPx(sz, this).coerceAtMost(maxRadius)
    val topRight = (if (ltr) cornerShape.topEnd else cornerShape.topStart).toPx(sz, this).coerceAtMost(maxRadius)
    val bottomRight = (if (ltr) cornerShape.bottomEnd else cornerShape.bottomStart).toPx(sz, this).coerceAtMost(maxRadius)
    val bottomLeft = (if (ltr) cornerShape.bottomStart else cornerShape.bottomEnd).toPx(sz, this).coerceAtMost(maxRadius)
    val pad = padding

    runtimeShaderEffect(
        key = "DispersionLens",
        shaderString = DispersionLensShader,
        uniformShaderName = "content",
    ) {
        setFloatUniform("size", sz.width, sz.height)
        setFloatUniform("offset", -pad, -pad)
        setFloatUniform("cornerRadii", topLeft, topRight, bottomRight, bottomLeft)
        setFloatUniform("refractionHeight", refractionHeight)
        setFloatUniform("refractionAmount", -refractionAmount)
        setFloatUniform("depthEffect", if (depthEffect) 1f else 0f)
        setFloatUniform("chromaticAberration", dispersion)
    }
}
