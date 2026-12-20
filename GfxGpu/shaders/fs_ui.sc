$input v_texcoord0, v_texcoord1, v_color0

#include <bgfx_shader.sh>

SAMPLER2D(s_texColor, 0);
SAMPLER2D(s_texMask, 1);
SAMPLER2D(s_texPat2, 2);
SAMPLER2D(s_texDest, 3);
uniform vec4 u_uiParams;  // x: mode, y: opacity, z: extra, w: effect
uniform vec4 u_uiParams2; // x: canvasW, y: canvasH, z: patW, w: patH
uniform vec4 u_uiParams3; // x: destOriginX, y: destOriginY, z: unused, w: patStartY
uniform vec4 u_uiParams4; // x: pat2W, y: pat2H, z: alpha1, w: alpha2

// mode: 0 solid, 1 tex, 2 mask*tex, 3 glyph, 4 glyph*pattern,
//       5 effect, 6 dual pattern, 7 pattern+color, 8 filter reflect
// effect: 1 resetA, 2 mulA, 3 vAlphaFade, 4 vFade, 5 hAlphaFade, 6 hFade, 7 xor

vec2 wrapUV(vec2 pixel, vec2 size)
{
	vec2 s = max(size, vec2(1.0, 1.0));
	vec2 p = pixel - s * floor(pixel / s);
	return p / s;
}

void emitGlyphColor(vec4 glyph, vec4 glyphColor, float op, out vec4 outColor)
{
	// 覆盖率必须写进 alpha，硬件 premul 混合才能按字形抠边；是否回写目标 alpha 由状态决定。
	outColor.r = glyphColor.r * glyph.r * op;
	outColor.g = glyphColor.g * glyph.g * op;
	outColor.b = glyphColor.b * glyph.b * op;
	outColor.a = glyph.a * op;
}

void emitGlyphCover(vec4 glyph, vec3 cover, float op, out vec4 outColor)
{
	outColor.r = cover.r * glyph.r * op;
	outColor.g = cover.g * glyph.g * op;
	outColor.b = cover.b * glyph.b * op;
	outColor.a = glyph.a * op;
}

void main()
{
	float mode = u_uiParams.x;
	float opacity = u_uiParams.y;
	vec4 color = v_color0;

	if (mode > 7.5)
	{
		vec4 dst = texture2D(s_texColor, v_texcoord0);
		vec4 src = texture2D(s_texColor, v_texcoord1);
		float f = u_uiParams.z;
		dst.rgb = (src.rgb - dst.rgb) * f + dst.rgb;
		gl_FragColor = dst;
		return;
	}

	if (mode > 4.5)
	{
		vec4 dst = texture2D(s_texColor, v_texcoord0);
		float effect = u_uiParams.w;
		float t = v_texcoord1.x;
		if (effect < 1.5)
		{
			dst.a = u_uiParams.z;
		}
		else if (effect < 2.5)
		{
			dst *= u_uiParams.z;
		}
		else if (effect < 3.5)
		{
			dst *= t;
		}
		else if (effect < 4.5)
		{
			dst = mix(v_color0, dst, t);
		}
		else if (effect < 5.5)
		{
			dst *= t;
		}
		else if (effect < 6.5)
		{
			dst = mix(v_color0, dst, t);
		}
		else
		{
			vec3 a = floor(dst.rgb * 255.0 + 0.5);
			vec3 b = floor(v_color0.rgb * 255.0 + 0.5);
			dst.r = float(int(a.x) ^ int(b.x)) / 255.0;
			dst.g = float(int(a.y) ^ int(b.y)) / 255.0;
			dst.b = float(int(a.z) ^ int(b.z)) / 255.0;
		}
		gl_FragColor = dst;
		return;
	}

	if (mode > 2.5)
	{
		vec4 glyph = texture2D(s_texColor, v_texcoord0);
		vec2 destPx = v_texcoord1 * vec2(max(u_uiParams2.x, 1.0), max(u_uiParams2.y, 1.0));
		vec2 patPx = vec2(destPx.x, u_uiParams3.w + (destPx.y - u_uiParams3.y));
		if (mode < 3.5)
		{
			emitGlyphColor(glyph, v_color0, opacity, color);
		}
		else if (mode < 4.5)
		{
			vec4 pat = texture2D(s_texMask, wrapUV(patPx, u_uiParams2.zw));
			emitGlyphCover(glyph, pat.rgb, opacity, color);
		}
		else if (mode < 6.5)
		{
			vec4 pat1 = texture2D(s_texMask, wrapUV(patPx, u_uiParams2.zw));
			vec4 pat2 = texture2D(s_texPat2, wrapUV(patPx, u_uiParams4.xy));
			vec3 cover = pat1.rgb * u_uiParams4.z + pat2.rgb * u_uiParams4.w;
			emitGlyphCover(glyph, cover, opacity, color);
		}
		else
		{
			vec4 pat = texture2D(s_texMask, wrapUV(patPx, u_uiParams2.zw));
			vec3 cover = pat.rgb * u_uiParams4.z + v_color0.rgb * (1.0 - u_uiParams4.z);
			emitGlyphCover(glyph, cover, opacity, color);
		}
		gl_FragColor = color;
		return;
	}

	if (mode > 0.5)
	{
		vec4 tex = texture2D(s_texColor, v_texcoord0);
		if (mode < 1.5)
		{
			color *= tex;
		}
		else
		{
			vec4 mask = texture2D(s_texMask, v_texcoord1);
			color *= tex;
			color *= mask.a;
		}
	}

	color *= opacity;
	gl_FragColor = color;
}
