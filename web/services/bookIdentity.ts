import { sha256Bytes } from './learning';

// Hash the actual EPUB bytes, never a filename, title, size or database ID.
// HTTP LAN origins without WebCrypto use the same SHA-256 implementation.
export async function bookContentHash(bytes: ArrayBuffer):Promise<string> {
  if(globalThis.crypto?.subtle){
    const digest=await crypto.subtle.digest('SHA-256',bytes);
    return Array.from(new Uint8Array(digest),x=>x.toString(16).padStart(2,'0')).join('');
  }
  return sha256Bytes(new Uint8Array(bytes));
}
