%{
  configs: [
    %{
      name: "default",
      plugins: [{AshCredo, []}],
      checks: %{
        extra: [
          {AshCredo.Check.Warning.ActionWithoutPolicy, []},
          {AshCredo.Check.Warning.AuthorizeFalse, []},
          {AshCredo.Check.Warning.AuthorizerWithoutPolicies, []},
          {AshCredo.Check.Warning.MissingAuthorizer, []},
          {AshCredo.Check.Warning.OverlyPermissivePolicy, []},
          {AshCredo.Check.Warning.RepoCallInResource, []},
          {AshCredo.Check.Warning.SensitiveAttributeExposed, []},
          {AshCredo.Check.Warning.SensitiveFieldInAccept, []},
          {AshCredo.Check.Warning.UnknownActionInPolicy, []},
          {AshCredo.Check.Warning.WildcardAcceptOnAction, []}
        ]
      }
    }
  ]
}
