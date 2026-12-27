using System.Security.Cryptography;
using DieCloud.Models;

namespace DieCloud.Services;

// DPAPI is part of the Windows Desktop runtime. No independent key material is persisted.
internal sealed class WindowsProfileProtection : IProfileProtection
{
    public byte[] Protect(byte[] plaintext) => ProtectedData.Protect(plaintext, null, DataProtectionScope.CurrentUser);
    public byte[] Unprotect(byte[] ciphertext) => ProtectedData.Unprotect(ciphertext, null, DataProtectionScope.CurrentUser);
}
