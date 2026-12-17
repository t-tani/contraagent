The Lean specification is a Lake package that another Lake project can require at a release's
tag (`subDir = "lean"`) and import as one module, `import Contraagent`, to prove its own
theorems from what a run promises flow code. `contraagent docs compatibility` ("The Lean
specification") says how, and lists its public names: the promises and the assumptions they
name, which a release changes only where it may break the public API. The example
`examples/lean/` of the documentation is such a project.
