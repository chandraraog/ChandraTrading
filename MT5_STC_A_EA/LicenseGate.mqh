#ifndef __STC_A_LICENSE_GATE_MQH__
#define __STC_A_LICENSE_GATE_MQH__

// The EA carries only the RSA public key. Keep keys/issuer_private.pem private.
#define LICENSE_PUBLIC_BLOB "BgIAAAAkAABSU0ExAAgAAAEAAQC3NQ6V/h941t9/Aa5BndhFprCz9dIAJD1JUKP+JCqsQglcPJwfBcEoPgs2jf/4tCT68f+YCCDnb4yey+xuRn7cjyMcNZ8lA4edp58F9tFr+uVv+kFKJd/HHJatXJbmRBtWhsqHnxJxchmw6+VzH6EJjNzkYNj+VzPn3IsnNbr7ZIgWmgnccsMyK0BvBkmSXmX8lWcMj3WVlif/Jn4ku8QI7cnWlTc5Ejnwfb9+GG3R8QwBs1ILD9s8YHofP4I0XbZnjgCva++qOhzKaVgrCA3XN+WpDLK76+j9d+EwTqmw5mdqWzcbm5Ep8EKS2ufij4MKAKRVIlj6IDhX6soLjcuu"

#import "advapi32.dll"
bool CryptAcquireContextW(ulong &provider,string container,string providerName,uint providerType,uint flags);
bool CryptImportKey(ulong provider,uchar &data[],uint dataLength,ulong publicKey,uint flags,ulong &key);
bool CryptCreateHash(ulong provider,uint algorithm,ulong key,uint flags,ulong &hash);
bool CryptHashData(ulong hash,uchar &data[],uint dataLength,uint flags);
bool CryptVerifySignatureW(ulong hash,uchar &signature[],uint signatureLength,ulong key,string description,uint flags);
bool CryptDestroyHash(ulong hash);
bool CryptDestroyKey(ulong key);
bool CryptReleaseContext(ulong provider,uint flags);
#import

bool VerifyStcLicenseSignature(const string payload,const string encodedSignature)
{
   uchar encodedText[];
   uchar emptyKey[];
   uchar publicBlob[];
   uchar signature[];
   uchar payloadBytes[];
   int n;
   n=StringToCharArray(LICENSE_PUBLIC_BLOB,encodedText,0,WHOLE_ARRAY,CP_ACP);
   if(n<=1) return false;
   ArrayResize(encodedText,n-1);
   if(CryptDecode(CRYPT_BASE64,encodedText,emptyKey,publicBlob)<=0) return false;

   n=StringToCharArray(encodedSignature,encodedText,0,WHOLE_ARRAY,CP_ACP);
   if(n<=1) return false;
   ArrayResize(encodedText,n-1);
   if(CryptDecode(CRYPT_BASE64,encodedText,emptyKey,signature)<=0) return false;

   n=StringToCharArray(payload,payloadBytes,0,WHOLE_ARRAY,CP_ACP);
   if(n<=1) return false;
   ArrayResize(payloadBytes,n-1);

   ulong provider=0,key=0,hash=0;
   bool ok=false;
   if(!CryptAcquireContextW(provider,"","",24,0xF0000000)) return false; // PROV_RSA_AES, VERIFYCONTEXT
   if(CryptImportKey(provider,publicBlob,(uint)ArraySize(publicBlob),0,0,key) &&
      CryptCreateHash(provider,0x0000800C,0,0,hash) && // CALG_SHA_256
      CryptHashData(hash,payloadBytes,(uint)ArraySize(payloadBytes),0))
      ok=CryptVerifySignatureW(hash,signature,(uint)ArraySize(signature),key,"",0);
   if(hash!=0) CryptDestroyHash(hash);
   if(key!=0) CryptDestroyKey(key);
   CryptReleaseContext(provider,0);
   return ok;
}

bool ValidateStcLicense(string &reason)
{
   const string filename="STC_A.lic";
   if(!FileIsExist(filename)) { reason="Missing MQL5/Files/STC_A.lic"; return false; }
   int file=FileOpen(filename,FILE_READ|FILE_TXT|FILE_ANSI);
   if(file==INVALID_HANDLE) { reason="Cannot read STC_A.lic"; return false; }
   string payload=FileReadString(file);
   string signature=FileReadString(file);
   FileClose(file);
   StringTrimLeft(payload); StringTrimRight(payload);
   StringTrimLeft(signature); StringTrimRight(signature);
   string fields[];
   if(StringSplit(payload,'|',fields)!=6 || fields[0]!="STCA1")
      { reason="License format is invalid"; return false; }
   if(!VerifyStcLicenseSignature(payload,signature))
      { reason="License signature is invalid"; return false; }
   if(fields[3]!=(string)AccountInfoInteger(ACCOUNT_LOGIN) || fields[4]!=AccountInfoString(ACCOUNT_SERVER))
      { reason="License does not match this MT5 account/server"; return false; }
   string today=TimeToString(TimeTradeServer(),TIME_DATE);
   if(today=="1970.01.01") today=TimeToString(TimeCurrent(),TIME_DATE);
   string expiry=fields[5];
   StringReplace(expiry,"-",".");
   if(StringLen(expiry)!=10 || today>expiry)
      { reason="License expired or has an invalid expiry date"; return false; }
   reason="Licensed through "+expiry;
   return true;
}

#endif
