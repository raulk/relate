### Fixed

- A `WHERE` predicate that holds a constant which must fail (a division by
  zero, an integer overflow, an out-of-range argument such as `left(s, -1)`,
  an invalid temporal literal) now raises when its clause starts, even when
  no row would reach it, as Neo4j does. Before, `MATCH (n:Person
  {name:'nobody'}) WHERE 1 <= 1999 / 0 RETURN n` answered no rows.
