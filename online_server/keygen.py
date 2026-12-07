import base64
import os
from nacl.signing import SigningKey


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def main():
    build_key = os.urandom(32)
    server_sk = SigningKey.generate()
    server_pk = server_sk.verify_key

    print("Add these to your GitHub Actions Secrets (Settings -> Secrets and variables -> Actions):\n")
    print("CASIOEMU_ONLINE_BUILD_KEY_ID=build-key-1")
    print(f"CASIOEMU_ONLINE_BUILD_KEY_B64={b64url(build_key)}")
    print("CASIOEMU_ONLINE_SERVER_KEY_ID=server-key-1")
    print(f"CASIOEMU_ONLINE_SERVER_PUBLIC_KEY_B64={b64url(bytes(server_pk))}")
    print("\nKeep these private in your server environment (.env):\n")
    print("SERVER_KEY_ID=server-key-1")
    print(f"SERVER_PRIVATE_KEY_B64={b64url(bytes(server_sk))}")
    print("BUILD_KEY_ID=build-key-1")
    print(f"BUILD_KEY_B64={b64url(build_key)}")


if __name__ == "__main__":
    main()
