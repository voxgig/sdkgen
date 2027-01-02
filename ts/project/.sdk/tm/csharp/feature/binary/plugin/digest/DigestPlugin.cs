// ProjectName SDK binary feature plugin: digest - SHA-256 and SHA-512, fed
// chunk by chunk and read once as base64. MD5 is not one.

using System.Security.Cryptography;

namespace ProjectNameSdk.Feature;

public sealed class BinaryDigestPlugin : IBinaryDigestPlugin
{
    public static readonly BinaryDigestPlugin Instance = new();

    public IBinaryHasher Hasher(string algorithm)
    {
        return new Sha("sha-512" == algorithm ? HashAlgorithmName.SHA512 : HashAlgorithmName.SHA256);
    }

    // The hashes that an upload in parts states, by their names in the model.
    // SHA-1 and MD5 are for an API that asks for one, and verify no file.
    IBinaryChecksum IBinaryDigestPlugin.Checksum(string name) => new Sha(name switch
    {
        "md5" => HashAlgorithmName.MD5,
        "sha1" => HashAlgorithmName.SHA1,
        "sha512" => HashAlgorithmName.SHA512,
        _ => HashAlgorithmName.SHA256,
    });

    private sealed class Sha : IBinaryChecksum
    {
        private readonly IncrementalHash _hash;

        public Sha(HashAlgorithmName name)
        {
            _hash = IncrementalHash.CreateHash(name);
        }

        public void Update(byte[] chunk) => _hash.AppendData(chunk);

        public string Digest() => Digest(false);

        // The hash so far, which goes on.
        public string Digest(bool hex)
        {
            var sum = _hash.GetCurrentHash();
            return hex ? Convert.ToHexString(sum).ToLowerInvariant() : Convert.ToBase64String(sum);
        }
    }
}
