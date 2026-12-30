mod bad_cap

// Missing `uses [IO]` — caught by `nc check --ai examples/bad_cap.nc`
pub fn leak() -> unit {
    print("should fail capability check")
}
