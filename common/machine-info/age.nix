{ config, lib, ... }:

let
  machines = config.machines;
in
{
  options.machines.age = {
    userKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "age1pq1kxwgeujpta3jj4997gsqrfnd8fn36wk9sa5ng4l8vg637wqdsc9entrryeypsfpl4pwprpj95wp9u435dn95fwkpqwpclwysk3ymjuhmqjgzrq3jrzcmdkghk26vytcgycyn5x8cgsraqp9gv74m73mkh3dhp8pa64sjw2c9d6x2spc38amwn8mea8ywkm9eaz6z9x3g5j3cpff98gk595f5yqdgvwj2yzfvfgrzy2ltus5sx9eykf3uf09t83f8mwnu6cquk0e2dv8c3t3stym28z8whexvwcnj5sn2npftced5evqvfcsjxamh384pf2xrwglqgjzlacsps0qrxjsg53q4psc84d7zmcmh4lcqle5ej94n5wlj54acshryf6rpkdax29uasfu3rx23xfnh057y0fyekvm9c045ntxcf3aejenepv8c2nuqp2wlvw53qy2mepysyd04caamt0cuvycn50p60wp5zjszgvwq4xxfapyrfvy7nz9xpdejswf8kcwlc5ywlg2k8zq2fd8jzl2uzsgvcpzr0f2nug7yg5dy8gsl2ajxgcjud09e5n34gzlhz5uwz5d3hjjy7pte0xnezjetrk33rj2apvc5sx3t2l2rcd6jvnugyk7j9996catlquvjllqyvxs9cvgcp3l8jq2jaxcqer3e247fxu9xax93hxe4y6r34clx955jp9renqftmkqysa7z7yhj38k3kjfrlq9ndvnd3ss8jc4tvm7scyuu5xftww5w2vrzaxrp95t7zfptmfgute79x0ng5jx9klr7ejvezmq687pg8kc9rkvy9rht3p4qeqs30g4jcmv44gy5r3djgtrn9xh6zwdlgw96t58yrv4tza6yy2u6as30frrku5e2cxe9ymq93d0jt4zcup7vhkyuzs3tv5ezj7srepxw5xdv4vq3srn2wl4yyyt69q5gf3npkffq8kmkx0mfvdu5sc5s75qcsgkg2v9rrxtzpjy85vdshgng4xdmdgqy2tdwxzz94xn9yl5uuezz8wqtc52pz96uuyf4vkyk8qnyrd7cyav7nw9eecvge7n64scey578q8nqvkln0uu3jyn28kcp8n9xsktxumxwsswp3m9gayrvn65ctxfcg76ax5c3adqypz4zgcumclx9yl9vzuddege5swp8seexxwlnptxg8zryanpcjzuucm27srq5s7wx9djlk5fhk4f5dwt60xps49pxmuv2nxag028cdn7j0z5y7aqdf4vrd22pcaemnxk3hptyh98pgjrlwfnhwqruf8r3s4wz0jd4aaz2ydu3943pxvjkshvd644zhzwdvwfvah2rqj8vxevu79eafqa7hasxf2mj0swhs3rmx7wr2yv3fgu4q7mywuukn9kyqdfy77jtpturnplkedfdy4adkw2nuamtm7f4dj7nkzkave4us4ue37txxwqywa54gt3yx4zmww5kf25w7vsyyjn3teu7jgvcsh9nkuutgcu9kggnpadtngyeax4f4we6pkd63fs8hwqe88x84yp2yd2ucwf4vutew87f4y67ygzvxu4l09r6jusxvv3sva00spp0yyz3mwssltxcyv22j33fsasmw7ddqgr9rpk6c8qdey2xt9fwapfghkyz9gfh39zhv2za2yw2vlpft9v3xf26jmvlenm867hc4qacvz2fdufjy4xe3zjyhxdfe9kg63c5tjfrv8hxznmp8z7cqc5epfx24k5y4yx5vnamwzka67g697vcz25ujj8shfyajajwmusxnt7r37d3xsmgs40wt2lgh49qp2t5xnn65va3vtc26ypg0jkptca567k4f0n5n0fadfvph5zlzk4e55qcpc89a32awg4h87rf8muley5d6c645xgu3yz7ujcvpdlx889uzc6ps0gzrtpj2vhd8yw0zw70"
      ];
      description = ''
        Post-quantum age recipients of the operator. They can read and edit
        every agenix secret. The identity is held only in KeePassXC and
        fetched on demand by agenix-keepassxc.
      '';
    };

    hostKeysByRole = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      description = ''
        Machine age recipients divided into their roles.
      '';
    };
  };

  config = {
    machines.age.hostKeysByRole = lib.mapAttrs
      (role: hosts: builtins.map (host: machines.hosts.${host}.ageKey) hosts)
      machines.withRole;
  };
}
