_:
let
  description = "Rewrite an existing doc/code section cleanly with minimal drift.";
  body = builtins.readFile ./skills/rewrite/body.md;
  skill = ''
    ---
    name: rewrite
    description: ${description}
    ---

    ${body}
  '';
in
{
  home.file = {
    ".agents/skills/rewrite/SKILL.md".text = skill;
  };
}
