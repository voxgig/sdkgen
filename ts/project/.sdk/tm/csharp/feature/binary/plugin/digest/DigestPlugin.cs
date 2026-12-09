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

    private sealed class Sha : IBinaryHasher
    {
        private readonly IncrementalHash _hash;

        public Sha(HashAlgorithmName name)
        {
            _hash = IncrementalHash.CreateHash(name);
        }

        public void Update(byte[] chunk) => _hash.AppendData(chunk);

        public string Digest() => Convert.ToBase64String(_hash.GetHashAndReset());
    }
}
