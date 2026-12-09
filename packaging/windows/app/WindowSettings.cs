using System;
using System.IO;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;

namespace LightNovelHub;

/// <summary>
/// Window preferences in data\window.json. The serializer skips
/// constructors, so every default is the type's zero value.
/// </summary>
[DataContract]
internal sealed class WindowSettings
{
    /// <summary>Closing the window quits instead of hiding it in the tray.</summary>
    [DataMember(Name = "closeExits")]
    public bool CloseExits { get; set; }

    /// <summary>The first hide to the tray has explained itself.</summary>
    [DataMember(Name = "trayHintShown")]
    public bool TrayHintShown { get; set; }

    [DataMember(Name = "left")]
    public int Left { get; set; }

    [DataMember(Name = "top")]
    public int Top { get; set; }

    /// <summary>Zero until the window has been closed once.</summary>
    [DataMember(Name = "width")]
    public int Width { get; set; }

    [DataMember(Name = "height")]
    public int Height { get; set; }

    [DataMember(Name = "maximized")]
    public bool Maximized { get; set; }

    public static WindowSettings Load(string file)
    {
        try
        {
            using var stream = File.OpenRead(file);
            return (WindowSettings?)Serializer.ReadObject(stream) ?? new WindowSettings();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or SerializationException)
        {
            return new WindowSettings();
        }
    }

    /// <summary>Best effort: a read-only folder only loses the preference.</summary>
    public void Save(string file)
    {
        var temp = file + ".tmp";
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            using (var stream = File.Create(temp)) Serializer.WriteObject(stream, this);
            if (File.Exists(file)) File.Replace(temp, file, null);
            else File.Move(temp, file);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
        }
    }

    private static DataContractJsonSerializer Serializer => new(typeof(WindowSettings));
}
