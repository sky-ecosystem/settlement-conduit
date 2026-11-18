# Loads CERTORAKEY from an untracked .env when present; see .env.example. Quotes around the value, which Foundry
# accepts in .env, are stripped because Make would keep them.
-include .env
CERTORAKEY := $(strip $(subst ",,$(subst ',,$(CERTORAKEY))))
export CERTORAKEY

# solc-select's binary and, on macOS with Homebrew, the keg-only JDK that certoraRun needs.
PATH := $(HOME)/.solc-select/artifacts/solc-0.8.24:$(PATH)
PATH := $(if $(wildcard /opt/homebrew/opt/openjdk@21/bin),/opt/homebrew/opt/openjdk@21/bin:,)$(PATH)

certora-conduit:; PATH=${PATH} certoraRun certora/SettlementConduit.conf$(if $(rule), --rule $(rule),)
certora-mom:; PATH=${PATH} certoraRun certora/SettlementConduitMom.conf$(if $(rule), --rule $(rule),)
