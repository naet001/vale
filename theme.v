import bobatea

// Ashen color theme (core palette from ashen.nvim variants/default).
// The terminal background is expected to be ashen background #121212;
// Vale only sets foreground colors (and palette selection backgrounds),
// it does not paint the full background.

fn ashen_g0() bobatea.Color {
	return bobatea.Color{ r: 0xe5, g: 0xe5, b: 0xe5 } // #E5E5E5
}

fn ashen_g2() bobatea.Color {
	return bobatea.Color{ r: 0xd5, g: 0xd5, b: 0xd5 } // #D5D5D5
}

fn ashen_g3() bobatea.Color {
	return bobatea.Color{ r: 0xb4, g: 0xb4, b: 0xb4 } // #B4B4B4
}

fn ashen_g5() bobatea.Color {
	return bobatea.Color{ r: 0x94, g: 0x94, b: 0x94 } // #949494
}

fn ashen_g8() bobatea.Color {
	return bobatea.Color{ r: 0x32, g: 0x32, b: 0x32 } // #323232
}

fn ashen_red_glowing() bobatea.Color {
	return bobatea.Color{ r: 0xdf, g: 0x64, b: 0x64 } // #DF6464
}

fn ashen_orange_smolder() bobatea.Color {
	return bobatea.Color{ r: 0xe4, g: 0x9a, b: 0x44 } // #E49A44
}

fn ashen_blue() bobatea.Color {
	return bobatea.Color{ r: 0x4a, g: 0x8b, b: 0x8b } // #4A8B8B
}

fn ashen_green_light() bobatea.Color {
	return bobatea.Color{ r: 0x62, g: 0x9c, b: 0x7d } // #629C7D
}
