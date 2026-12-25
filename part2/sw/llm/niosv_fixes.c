// Workaround for a Nios V/g (Quartus 26.3) pipeline hazard: an integer load
// followed directly by fmv.w.x on the loaded register moves the load's
// *address* into the float register. newlib's powf has that pattern on its
// y == 0 shortcut, which llama2.c's RoPE hits every token. Handle y == 0
// here so that path is never taken. (Linked with -Wl,--wrap=powf.)
float __real_powf(float x, float y);
float __wrap_powf(float x, float y)
{
    if (y == 0.0f) return 1.0f;
    return __real_powf(x, y);
}
