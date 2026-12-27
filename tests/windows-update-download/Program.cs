using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using DieCloud.Services;

// Offline transfer tests. The production downloader receives a mock HTTP handler.
// No browser, network, installer, executable or real user profile is used.
const string release = "https://github.com/siemens33/DieCloud-MacOS/releases/download/v5.4.0/";
const string packageName = "DieCloud-5.4.0-windows-x64.zip";
const string cdn = "https://release-assets.githubusercontent.com/fixture/package?token=synthetic";
byte[] payload = Encoding.UTF8.GetBytes("only synthetic ZIP test bytes");
string sha = Convert.ToHexString(SHA256.HashData(payload)).ToLowerInvariant();
byte[] Manifest(string sum) => Encoding.ASCII.GetBytes(sum + "  " + packageName + "\n");
var package = new UpdatePackage(new UpdateVersion(5,4,0), packageName, new Uri(release+packageName), "",
    payload.Length,new Uri(release+"SHA256SUMS.txt"));
int count=0;

void Check(bool ok,string description)
{
    if (!ok) throw new InvalidOperationException(description);
    count++;
}

HttpResponseMessage Bytes(byte[] data,long? length=null)
{
    var response = new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(data) };
    if (length.HasValue) response.Content.Headers.ContentLength = length;
    return response;
}
HttpResponseMessage Redirect(string target)
{
    var response = new HttpResponseMessage(HttpStatusCode.Redirect);
    response.Headers.Location = new Uri(target);
    return response;
}

string[] TempDirs()=>Directory.GetDirectories(Path.GetTempPath(),"DieCloud-update-*").Order().ToArray();
Func<HttpRequestMessage,CancellationToken,Task<HttpResponseMessage>> Transfer(Func<HttpResponseMessage> getManifest,
    Func<HttpRequestMessage,CancellationToken,Task<HttpResponseMessage>> getAsset) => (request, token) =>
{
    Check(request.Method == HttpMethod.Get && request.Headers.Authorization == null &&
        !request.Headers.Contains("Cookie"), "Downloader must never send credentials");
    return request.RequestUri?.AbsoluteUri == release+"SHA256SUMS.txt"
        ? Task.FromResult(getManifest()) : getAsset(request,token);
};
Task<HttpResponseMessage> Return(HttpResponseMessage response)=>Task.FromResult(response);

async Task ExpectFailure<T>(string description,Func<HttpRequestMessage,CancellationToken,Task<HttpResponseMessage>> handler,
    CancellationToken token=default) where T:Exception
{
    var before=TempDirs();
    using var client=new HttpClient(new FakeTransfer(handler));
    try
    {
        VerifiedUpdate unexpected=await new UpdateDownloader(client).DownloadAsync(package,null,token);
        UpdateDownloader.Remove(unexpected);
        throw new InvalidOperationException("Download unexpectedly succeeded: "+description);
    }
    catch (T) { Check(true,description); }
    Check(before.SequenceEqual(TempDirs()), "Failed transfer leaked its private temp directory: "+description);
}

Check(UpdateDownloader.CanDownload(package),"Bound official release package");
Check(!UpdateDownloader.CanDownload(package with { ManifestUrl=null }),"Missing manifest cannot download");
Check(!UpdateDownloader.CanDownload(package with { ManifestUrl=new Uri(release+"elsewhere.txt") }),"Manifest must have exact published name");
Check(!UpdateDownloader.CanDownload(package with { Url=new Uri("https://github.com/unrelated/project/releases/download/v5.4.0/"+packageName) }),"Initial URL cannot escape repository");
Check(!UpdateDownloader.CanDownload(package with { AssetBytes=UpdateDownloadPolicy.AssetLimit+1 }),"Oversize package refused");
Check(!UpdateDownloader.CanDownload(package with { AssetName="../unsafe.exe" }),"Path traversal refused");

var calls=new List<string>();
var transfer=Transfer(()=>Bytes(Manifest(sha)),(request,_)=>{
    calls.Add(request.RequestUri!.AbsoluteUri);
    return Return(request.RequestUri.AbsoluteUri==cdn ? Bytes(payload) : Redirect(cdn));
});
var baseline=TempDirs();
using (var client=new HttpClient(new FakeTransfer(transfer)))
{
    var progress=new InlineProgress();
    var downloaded=await new UpdateDownloader(client).DownloadAsync(package,progress,CancellationToken.None);
    try
    {
        Check(calls.SequenceEqual([release+packageName,cdn]),"Valid package redirect follows exact GitHub URL then allowlisted CDN");
        Check(Path.GetFileName(downloaded.Path)==packageName && File.Exists(downloaded.Path),"Verified file retains official package name");
        Check(File.ReadAllBytes(downloaded.Path).SequenceEqual(payload) && downloaded.Bytes==payload.Length && downloaded.Checksum==sha,"Verified bytes and digest");
        Check(!File.Exists(downloaded.Path+".part"),"Partial file cannot survive successful rename");
        Check(progress.Items.Any(p=>p.Total==payload.Length && p.Received==payload.Length),"Progress reports full verified package");
        await using(var readLock=await UpdateDownloader.OpenVerifiedAsync(downloaded,CancellationToken.None))
            Check(readLock.Length==payload.Length,"Verified portable file is rechecked and accessible for explicit reveal");
        File.WriteAllBytes(downloaded.Path,new byte[payload.Length]);
        try
        {
            await using var unexpected=await UpdateDownloader.OpenVerifiedAsync(downloaded,CancellationToken.None);
            throw new InvalidOperationException("Modified verified file was accepted");
        }
        catch(InvalidDataException) { Check(true,"Modified verified file is rejected on second verification"); }
    }
    finally { UpdateDownloader.Remove(downloaded); }
}
Check(baseline.SequenceEqual(TempDirs()),"Caller cleanup removes successful disposable fixture");

await ExpectFailure<InvalidDataException>("SHA mismatch cannot yield a package",Transfer(()=>Bytes(Manifest(new string('0',64))),
    (_,_)=>Return(Bytes(payload))));
await ExpectFailure<InvalidDataException>("Content-Length inconsistent with release",Transfer(()=>Bytes(Manifest(sha)),
    (_,_)=>Return(Bytes(payload,payload.Length+10))));
await ExpectFailure<InvalidDataException>("Truncated transfer cannot yield a package",Transfer(()=>Bytes(Manifest(sha)),
    (_,_)=>Return(Bytes(payload[..^1],payload.Length))));
await ExpectFailure<InvalidDataException>("Overlong stream cannot yield a package",Transfer(()=>Bytes(Manifest(sha)),
    (_,_)=>Return(Bytes([..payload,1],payload.Length))));
await ExpectFailure<InvalidDataException>("Oversize manifest rejected before file creation",Transfer(
    ()=>Bytes(new byte[UpdateDownloadPolicy.ManifestLimit+1]),(_,_)=>throw new InvalidOperationException("Unexpected asset request")));
await ExpectFailure<InvalidDataException>("Duplicate matching checksum rejected",Transfer(
    ()=>Bytes([..Manifest(sha),..Manifest(sha)]),(_,_)=>throw new InvalidOperationException("Unexpected asset request")));
await ExpectFailure<InvalidDataException>("Redirect to untrusted host rejected",Transfer(()=>Bytes(Manifest(sha)),
    (_,_)=>Return(Redirect("https://release-assets.githubusercontent.com.evil.invalid/asset"))));
await ExpectFailure<InvalidDataException>("Downgrade redirect rejected",Transfer(()=>Bytes(Manifest(sha)),
    (_,_)=>Return(Redirect("http://github.com/asset"))));
await ExpectFailure<HttpRequestException>("Partial HTTP response rejected",Transfer(()=>Bytes(Manifest(sha)),
    (_,_)=>Return(new HttpResponseMessage(HttpStatusCode.PartialContent){Content=new ByteArrayContent(payload)})));

using(var cts=new CancellationTokenSource())
{
    await ExpectFailure<OperationCanceledException>("Cancelled asset transfer removes partial directory",Transfer(
        ()=>Bytes(Manifest(sha)),(_,token)=>{cts.Cancel();token.ThrowIfCancellationRequested();throw new InvalidOperationException();}),cts.Token);
}

byte[] releaseJson=JsonSerializer.SerializeToUtf8Bytes(new[] {
    new {draft=false,prerelease=false,tag_name="v5.4.0",body="Test",assets=new[] {
        new {name=packageName,state="uploaded",size=payload.Length,browser_download_url=release+packageName},
        new {name="SHA256SUMS.txt",state="uploaded",size=80,browser_download_url=release+"SHA256SUMS.txt"}
    }}
});
var selected=UpdateReleasePolicy.Select(releaseJson,new UpdateVersion(5,2,1),UpdateArchitecture.X64).Package;
Check(selected != null && selected.AssetBytes==payload.Length && selected.ManifestUrl?.AbsoluteUri==release+"SHA256SUMS.txt",
    "Stable release policy binds exact published package size and manifest");
Check(UpdateOfferPresentation.Notes(" Alpha\r\n\tBeta\u202e\0 ")=="Alpha\n Beta","Notes normalize line endings and strip invisible controls");
Check(UpdateOfferPresentation.Notes("\0") == UpdateOfferPresentation.NoNotes,"Invisible-only notes fallback");
Check(UpdateOfferPresentation.Notes("<script>not executable</script>")=="<script>not executable</script>","Plain text preserves literal markup");
string cap=UpdateOfferPresentation.Notes(new string('x',UpdateOfferPresentation.NotesLimit-1)+"😀!");
Check(cap.EndsWith("… Заметки сокращены.") && !cap.Contains('�'),"Notes cap does not split Unicode surrogate pair");
Console.WriteLine($"PASS {count} Windows updater transfer/presentation checks; fully offline, no installer execution.");

sealed class FakeTransfer(Func<HttpRequestMessage,CancellationToken,Task<HttpResponseMessage>> handler): HttpMessageHandler
{
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request,CancellationToken cancellationToken)=>
        handler(request,cancellationToken);
}
sealed class InlineProgress : IProgress<DownloadProgress>
{
    public readonly List<DownloadProgress> Items=[];
    public void Report(DownloadProgress value)=>Items.Add(value);
}
