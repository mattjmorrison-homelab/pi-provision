#!/usr/bin/env bats

setup() {
  export PATH="$BATS_TEST_DIRNAME/mocks:$PATH"
  export CAPTURE_DIR="$BATS_TEST_TMPDIR"
  SCRIPT="$BATS_TEST_DIRNAME/../scripts/simulate-updates.sh"
  unset PI_SSH SSH_KEY_FILE PI_NAME MODE MOCK_SIMULATE_OUTPUT
}

@test "fails with no target given when the prompt is answered with an empty line" {
  run bash -c "printf '\n' | bash '$SCRIPT'"
  [ "$status" -eq 1 ]
  [[ "$output" == *"No target given."* ]]
}

@test "skips the prompt when PI_SSH is already set" {
  export PI_SSH="pi@testhost"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
}

@test "derives PI_NAME from the host part of PI_SSH" {
  export PI_SSH="pi@pi1.local"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q "PI_NAME='pi1'" "$CAPTURE_DIR/ssh.calls"
}

@test "respects an explicit PI_NAME override" {
  export PI_SSH="pi@testhost"
  export PI_NAME="custom-name"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q "PI_NAME='custom-name'" "$CAPTURE_DIR/ssh.calls"
}

@test "passes -i SSH_KEY_FILE when set (CI mode)" {
  export PI_SSH="pi@testhost"
  export SSH_KEY_FILE="/tmp/fake-key"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q -- "-i /tmp/fake-key" "$CAPTURE_DIR/ssh.calls"
}

@test "defaults to dist-upgrade when MODE is unset" {
  export PI_SSH="pi@testhost"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q "MODE='dist-upgrade'" "$CAPTURE_DIR/ssh.calls"
  grep -q "apt-get -s \"\$MODE\"" "$CAPTURE_DIR/ssh.stdin"
}

@test "passes through an explicit MODE override" {
  export PI_SSH="pi@testhost"
  export MODE="upgrade"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q "MODE='upgrade'" "$CAPTURE_DIR/ssh.calls"
}

@test "remote heredoc only simulates, never runs a real upgrade or dist-upgrade" {
  export PI_SSH="pi@testhost"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q "apt-get update" "$CAPTURE_DIR/ssh.stdin"
  grep -q "apt-get -s" "$CAPTURE_DIR/ssh.stdin"
  ! grep -q -- "-y" "$CAPTURE_DIR/ssh.stdin"
}

@test "does not flag a warning when no package would be removed" {
  export PI_SSH="pi@testhost"
  export MOCK_SIMULATE_OUTPUT="Inst fake-pkg [1.0] (2.0 Debian:stable [arm64])"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" != *"::warning::"* ]]
}

@test "flags removed packages with a warning annotation when the simulation would remove one" {
  export PI_SSH="pi@testhost"
  export MOCK_SIMULATE_OUTPUT=$'Inst fake-pkg [1.0] (2.0 Debian:stable [arm64])\nRemv old-pkg [1.0]'
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"::warning::"* ]]
  [[ "$output" == *"Remv old-pkg [1.0]"* ]]
}
