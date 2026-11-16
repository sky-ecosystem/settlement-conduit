# Loads CERTORAKEY from an untracked .env when present; see .env.example.
-include .env
export CERTORAKEY

PATH := $(HOME)/.solc-select/artifacts/solc-0.8.24:$(PATH)

certora-conduit:; PATH=${PATH} certoraRun certora/SettlementConduit.conf$(if $(rule), --rule $(rule),)
certora-mom:; PATH=${PATH} certoraRun certora/SettlementConduitMom.conf$(if $(rule), --rule $(rule),)
