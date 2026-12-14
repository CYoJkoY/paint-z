namespace PaintZ.SampleChannels;

public static class Channels
{
    public static byte Invert(byte channel) => (byte)(255 - channel);
}
