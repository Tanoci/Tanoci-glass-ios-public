# CRPSmartGlasses privacy manifest

Apple's ITMS-91061 email identifies `Frameworks/CRPSmartGlasses.framework/CRPSmartGlasses` as containing BoringSSL / openssl_grpc. The BoringSSL upstream manifest declares no tracking, collected data, or required-reason APIs: <https://github.com/google/boringssl/blob/main/PrivacyInfo.xcprivacy>.

The same declaration is stored at `Vendor/PrivacyManifests/CRPSmartGlasses/PrivacyInfo.xcprivacy` and copied to the root of the framework bundle by `Scripts/import_vendor_sdk.py`. Xcode's existing `CodeSignOnCopy` embed setting signs the copied framework during an app build.

This addresses the missing-manifest validation for the identified BoringSSL payload. CRPSmartGlasses is a vendor umbrella framework, so this declaration must be confirmed against the vendor's complete data-collection and required-API practices before App Store release. The provider-signed SDK remains preferred; this local manifest does not establish the provider's signature or certify the rest of the vendor SDK.
