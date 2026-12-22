#import <ApplicationServices/ApplicationServices.h>
#import <AVFoundation/AVFoundation.h>
#import <Security/Security.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
// usage (through `open --args`): probe <out file> <keychain item> add|read
int main(int c, char **v) { @autoreleasepool {
  if (c < 4) return 2;
  FILE *f = fopen(v[1], "w");
  fprintf(f, "build=%s access=%d listen=%d mic=%ld", BUILD, AXIsProcessTrusted(), CGPreflightListenEventAccess(),
          (long)[AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]);
  SecKeychainSetUserInteractionAllowed(false);
  OSStatus s; UInt32 n = 0; void *d = NULL;
  if (!strcmp(v[3], "add")) s = SecKeychainAddGenericPassword(NULL, strlen(v[2]), v[2], 1, "a", 6, "secret", NULL);
  else s = SecKeychainFindGenericPassword(NULL, strlen(v[2]), v[2], 1, "a", &n, &d, NULL);
  fprintf(f, " keychain-%s=%d\n", v[3], (int)s); fclose(f);
} return 0; }
