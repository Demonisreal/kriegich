#version 460 core
precision highp float;

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uTime;
uniform sampler2D uPhoto;

out vec4 color;

void main() {
  vec2 u = FlutterFragCoord().xy / uSize;
  vec3 o = texture(uPhoto, u).rgb;

  // nur das helle Wasser fällt, Fels und Gras daneben stehen
  float fall = smoothstep(.36, .6, dot(o, vec3(.3, .5, .2))) * smoothstep(.16, .19, u.x) *
               (1. - smoothstep(.71, .74, u.x)) * (1. - smoothstep(.62, .7, u.y));
  float drop = .05 + .02 * sin(u.x * 43.);
  float a = fract(uTime);
  float b = fract(uTime + .5);
  // zwei versetzte Schleifen blenden ineinander, so sieht man keinen Rücksprung
  vec3 first = texture(uPhoto, vec2(u.x, abs(u.y - drop * (a - .5)))).rgb;
  vec3 second = texture(uPhoto, vec2(u.x - .004, abs(u.y - drop * (b - .5)))).rgb;

  // das Becken darunter, nach vorn mit größeren Wellen
  float pool = smoothstep(.71, .76, u.y) * (1. - smoothstep(.9, .93, u.y));
  float near = (u.y - .71) * 1.6 + .35;
  vec2 wave = vec2(sin(u.y * 150. + uTime * 5.) * .004 + sin(u.y * 67. - uTime * 3.) * .003,
                   sin(u.x * 26. + uTime * 4.) * .002);
  vec3 rest = texture(uPhoto, u + wave * near * pool).rgb;

  color = vec4(mix(rest, mix(first, second, abs(a * 2. - 1.)), fall), 1.);
}
