using PaintDotNet.FileTypes;

namespace PaintZ.FileTypeSample;

public sealed class PaintZFileTypeFactory : IFileTypeFactory
{
    public IFileType[] CreateFileTypes(IFileTypeHost host) => [new PaintZFileType(host)];
}

public sealed class PaintZFileType(IFileTypeHost host)
    : FileType(host, "PaintZ FileType Sample", FileTypeOptions.Create() with
    {
        LoadExtensions = [".pzsample"],
    })
{
    protected override IFileTypeLoader OnCreateLoader() => throw new NotSupportedException("The sample verifies FileType discovery only.");

    protected override IFileTypeSaver OnCreateSaver() => throw new NotSupportedException("The sample does not implement saving.");
}
