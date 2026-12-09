local ADDON, Catalogue = ...
-- Exact classifier identities of the released Catalogue files. Regenerate them whenever a classifier file changes.
Catalogue.Build = { debug = false }
Catalogue.MEDIA = "Interface/AddOns/" .. ADDON .. "/media/"
Catalogue.CatalogueIdentity = { contract = "catalogue-semantics-v1", baselineHash = "bc8c04d59b33b3f4c32e029f4979a516cfe2a1f7e2b7911ce0fc82c064606d00", topologyCodeHash = "f3281a312cc159b81a15b9bdce5ceab7a03a7519ebf66e579f2b433080e6f6a6" }
Catalogue.ExpansionIdentity = { contract = "catalogue-expansion-index-v1", hash = "2ffaa669df7e3879dcee0feec9b9ef4be3ed2c1e9d8941e3c2e343be88e1c3f0" }
